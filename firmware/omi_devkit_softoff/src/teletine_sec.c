/*
 * BLE LE Secure Connections encryption, single-owner binding, software unbind,
 * and Yuyin/Teletine-compatible advertising.
 *
 * Adapted from Yuyin (余音) firmware/yuyin.c (MIT License, © 2026 Mingyang)
 * for Coilfish Teletine Biscuit firmware with Soft-Off flash isolation
 * (storage_partition shrunk to 0xEC000..0xF3000; 0xF3000..0xF4000 reserved for softoff).
 */
#include "teletine_sec.h"

#include <stdio.h>
#include <string.h>
#include <zephyr/bluetooth/bluetooth.h>
#include <zephyr/bluetooth/conn.h>
#include <zephyr/bluetooth/gatt.h>
#include <zephyr/bluetooth/hci.h>
#include <zephyr/kernel.h>
#include <zephyr/logging/log.h>
#if IS_ENABLED(CONFIG_SETTINGS)
#include <zephyr/settings/settings.h>
#endif

LOG_MODULE_REGISTER(teletine_sec, CONFIG_LOG_DEFAULT_LEVEL);

extern struct k_sem pusher_wake_sem;

#define TT_PROTO                   1
#define TT_FLAG_OWNED              0x01
#define TT_SECURE_TIMEOUT_OWNED_MS 5000  /* bonded phone re-encrypts right away */
#define TT_SECURE_TIMEOUT_NEW_MS   60000 /* first pairing waits for system Pair dialog */

static const uint8_t audio_uuid[16] = {BT_UUID_128_ENCODE(0x19B10000, 0xE8F2, 0x537E, 0x4F6C, 0xD104768A1214)};
static const uint8_t dfu_uuid[16] = {BT_UUID_128_ENCODE(0x00001530, 0x1212, 0xEFDE, 0x1523, 0x785FEABCD123)};

/* Name "Teletine-XX" (11 bytes) + 2B AD hdr = 13B; + DFU UUID128 (18B) = 31B exact <= 31B BLE limit! */
static char dev_name[CONFIG_BT_DEVICE_NAME_MAX + 1] = "Teletine";
static uint8_t addr_tail[3];
static uint8_t mfg[2 + 5];

static struct bt_data ad[] = {
    BT_DATA_BYTES(BT_DATA_FLAGS, (BT_LE_AD_GENERAL | BT_LE_AD_NO_BREDR)),
    BT_DATA(BT_DATA_UUID128_ALL, audio_uuid, sizeof(audio_uuid)),
    BT_DATA(BT_DATA_MANUFACTURER_DATA, mfg, sizeof(mfg)),
};

static struct bt_data sd[] = {
    BT_DATA(BT_DATA_NAME_COMPLETE, dev_name, 0),
    BT_DATA(BT_DATA_UUID128_ALL, dfu_uuid, sizeof(dfu_uuid)),
};

#if IS_ENABLED(CONFIG_TELETINE_BLE_SECURITY)

static void count_bond(const struct bt_bond_info *info, void *data)
{
    ARG_UNUSED(info);
    (*(int *)data)++;
}

static bool has_owner(void)
{
    int n = 0;
    bt_foreach_bond(BT_ID_DEFAULT, count_bond, &n);
    return n > 0;
}

static void fill_adv(void)
{
    mfg[0] = 0xFF; /* company id 0xFFFF (Yuyin-compatible discovery payload) */
    mfg[1] = 0xFF;
    mfg[2] = 0x59; /* 'Y' */
    mfg[3] = (TT_PROTO << 4) | (has_owner() ? TT_FLAG_OWNED : 0);
    memcpy(&mfg[4], addr_tail, 3);
    sd[0].data_len = strlen(dev_name);
}

int teletine_sec_adv_start(void)
{
    fill_adv();
    /* Keep fixed identity address in advertising so unpaired scanners don't see
     * a new device every 15 minutes, while BT_PRIVACY distributes our IRK during bonding. */
    static const struct bt_le_adv_param param = BT_LE_ADV_PARAM_INIT(
        BT_LE_ADV_OPT_CONNECTABLE | BT_LE_ADV_OPT_USE_IDENTITY,
        BT_GAP_ADV_FAST_INT_MIN_2,
        BT_GAP_ADV_FAST_INT_MAX_2,
        NULL);
    int err = bt_le_adv_start(&param, ad, ARRAY_SIZE(ad), sd, ARRAY_SIZE(sd));
    if (err && err != -EALREADY) {
        LOG_ERR("adv start failed (%d)", err);
    }
    return err == -EALREADY ? 0 : err;
}

static void adv_refresh(struct k_work *w)
{
    ARG_UNUSED(w);
    fill_adv();
    int err = bt_le_adv_update_data(ad, ARRAY_SIZE(ad), sd, ARRAY_SIZE(sd));
    if (err) {
        teletine_sec_adv_start();
    }
}
static K_WORK_DELAYABLE_DEFINE(adv_refresh_work, adv_refresh);

/* ---------- pairing policy ---------- */

static enum bt_security_err pairing_accept(struct bt_conn *conn, const struct bt_conn_pairing_feat *const feat)
{
    ARG_UNUSED(conn);
    ARG_UNUSED(feat);
    if (has_owner()) {
        LOG_WRN("pairing rejected: pendant already has an owner");
        return BT_SECURITY_ERR_PAIR_NOT_ALLOWED;
    }
    return BT_SECURITY_ERR_SUCCESS;
}

static void pairing_cancel(struct bt_conn *conn)
{
    ARG_UNUSED(conn);
    LOG_INF("pairing cancelled");
}

static struct bt_conn_auth_cb auth_cb = {
    .pairing_accept = pairing_accept,
    .cancel = pairing_cancel,
};

static void pairing_complete(struct bt_conn *conn, bool bonded)
{
    ARG_UNUSED(conn);
    LOG_INF("paired, bonded=%d -> owner set", bonded);
    k_work_reschedule(&adv_refresh_work, K_MSEC(100));
}

static void pairing_failed(struct bt_conn *conn, enum bt_security_err reason)
{
    ARG_UNUSED(conn);
    LOG_WRN("pairing failed (%d)", reason);
}

static struct bt_conn_auth_info_cb auth_info_cb = {
    .pairing_complete = pairing_complete,
    .pairing_failed = pairing_failed,
};

/* ---------- drop unencrypted connections ---------- */

static struct bt_conn *pending_conn;

static void secure_timeout(struct k_work *w)
{
    ARG_UNUSED(w);
    if (pending_conn && bt_conn_get_security(pending_conn) < BT_SECURITY_L2) {
        LOG_WRN("link not encrypted in time, disconnecting");
        bt_conn_disconnect(pending_conn, BT_HCI_ERR_AUTH_FAIL);
    }
}
static K_WORK_DELAYABLE_DEFINE(secure_work, secure_timeout);

static void on_connected(struct bt_conn *conn, uint8_t err)
{
    if (err) {
        return;
    }
    if (pending_conn) {
        bt_conn_unref(pending_conn);
    }
    pending_conn = bt_conn_ref(conn);
    bool owned = has_owner();
    /* Do not send an unsolicited Security Request on connect (breaks iOS/macOS).
     * Encrypted GATT characteristics naturally trigger OS pairing on first subscribe/write. */
    k_work_reschedule(&secure_work, K_MSEC(owned ? TT_SECURE_TIMEOUT_OWNED_MS : TT_SECURE_TIMEOUT_NEW_MS));
}

static void on_disconnected(struct bt_conn *conn, uint8_t reason)
{
    ARG_UNUSED(reason);
    if (pending_conn == conn) {
        k_work_cancel_delayable(&secure_work);
        bt_conn_unref(pending_conn);
        pending_conn = NULL;
    }
    k_work_reschedule(&adv_refresh_work, K_MSEC(200));
}

static void on_security_changed(struct bt_conn *conn, bt_security_t level, enum bt_security_err err)
{
    LOG_INF("security level %d (err %d)", level, err);
    if (!err && level >= BT_SECURITY_L2) {
        if (conn == pending_conn) {
            k_work_cancel_delayable(&secure_work);
        }
        k_sem_give(&pusher_wake_sem);
    }
}

BT_CONN_CB_DEFINE(teletine_sec_conn_cb) = {
    .connected = on_connected,
    .disconnected = on_disconnected,
    .security_changed = on_security_changed,
};

/* ---------- control service (software unbind) ---------- */

static void unbind_deferred(struct k_work *w)
{
    ARG_UNUSED(w);
    int err = bt_unpair(BT_ID_DEFAULT, NULL);
    LOG_INF("all bonds removed (%d)", err);
    k_work_reschedule(&adv_refresh_work, K_MSEC(300));
}
static K_WORK_DELAYABLE_DEFINE(unbind_work, unbind_deferred);

static ssize_t ctrl_read(struct bt_conn *conn,
                         const struct bt_gatt_attr *attr,
                         void *buf,
                         uint16_t len,
                         uint16_t offset)
{
    uint8_t v[2] = {TT_PROTO, has_owner() ? TT_FLAG_OWNED : 0};
    return bt_gatt_attr_read(conn, attr, buf, len, offset, v, sizeof(v));
}

static ssize_t ctrl_write(struct bt_conn *conn,
                          const struct bt_gatt_attr *attr,
                          const void *buf,
                          uint16_t len,
                          uint16_t offset,
                          uint8_t flags)
{
    ARG_UNUSED(conn);
    ARG_UNUSED(attr);
    ARG_UNUSED(offset);
    ARG_UNUSED(flags);
    if (len < 1) {
        return BT_GATT_ERR(BT_ATT_ERR_INVALID_ATTRIBUTE_LEN);
    }
    if (((const uint8_t *)buf)[0] == TELETINE_CMD_UNBIND) {
        LOG_INF("owner requested unbind");
        k_work_reschedule(&unbind_work, K_MSEC(300));
        return len;
    }
    return BT_GATT_ERR(BT_ATT_ERR_NOT_SUPPORTED);
}

static struct bt_uuid_128 tt_svc_uuid = BT_UUID_INIT_128(TELETINE_CTRL_SERVICE_UUID);
static struct bt_uuid_128 tt_ctrl_uuid = BT_UUID_INIT_128(TELETINE_CTRL_CHAR_UUID);

BT_GATT_SERVICE_DEFINE(teletine_ctrl_svc,
                       BT_GATT_PRIMARY_SERVICE(&tt_svc_uuid),
                       BT_GATT_CHARACTERISTIC(&tt_ctrl_uuid.uuid,
                                              BT_GATT_CHRC_READ | BT_GATT_CHRC_WRITE,
                                              BT_GATT_PERM_READ_ENCRYPT | BT_GATT_PERM_WRITE_ENCRYPT,
                                              ctrl_read,
                                              ctrl_write,
                                              NULL), );

int teletine_sec_after_bt_enable(void)
{
#if IS_ENABLED(CONFIG_SETTINGS)
    int err = settings_subsys_init();
    if (!err) {
        err = settings_load();
    }
    if (err) {
        LOG_ERR("settings init/load failed (%d)", err);
    }
#endif

    static bool registered;
    if (!registered) {
        registered = true;
        bt_conn_auth_cb_register(&auth_cb);
        bt_conn_auth_info_cb_register(&auth_info_cb);
    }

    bt_addr_le_t addrs[CONFIG_BT_ID_MAX];
    size_t count = ARRAY_SIZE(addrs);
    bt_id_get(addrs, &count);
    if (count > 0) {
        const uint8_t *a = addrs[0].a.val;
        addr_tail[0] = a[2];
        addr_tail[1] = a[1];
        addr_tail[2] = a[0];
        snprintf(dev_name, sizeof(dev_name), "Teletine-%02X", a[0]);
        bt_set_name(dev_name);
    }

    LOG_INF("%s, owner: %s", dev_name, has_owner() ? "yes" : "no (open for pairing)");
    return 0;
}

bool teletine_sec_link_secure(struct bt_conn *conn)
{
    return conn && bt_conn_get_security(conn) >= BT_SECURITY_L2;
}

#else /* !CONFIG_TELETINE_BLE_SECURITY (unencrypted fallback) */

int teletine_sec_after_bt_enable(void)
{
    bt_addr_le_t addrs[CONFIG_BT_ID_MAX];
    size_t count = ARRAY_SIZE(addrs);
    bt_id_get(addrs, &count);
    if (count > 0) {
        const uint8_t *a = addrs[0].a.val;
        snprintf(dev_name, sizeof(dev_name), "Teletine-%02X", a[0]);
        bt_set_name(dev_name);
    }
    return 0;
}

int teletine_sec_adv_start(void)
{
    static struct bt_data ad_open[] = {
        BT_DATA_BYTES(BT_DATA_FLAGS, (BT_LE_AD_GENERAL | BT_LE_AD_NO_BREDR)),
        BT_DATA(BT_DATA_UUID128_ALL, audio_uuid, sizeof(audio_uuid)),
    };
    sd[0].data_len = strlen(dev_name);
    int err = bt_le_adv_start(BT_LE_ADV_CONN, ad_open, ARRAY_SIZE(ad_open), sd, ARRAY_SIZE(sd));
    return err == -EALREADY ? 0 : err;
}

bool teletine_sec_link_secure(struct bt_conn *conn)
{
    return conn != NULL;
}

#endif /* CONFIG_TELETINE_BLE_SECURITY */
