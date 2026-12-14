#include "diag_pcm.h"

#ifdef CONFIG_OMI_DIAG_PCM

#include <string.h>
#include <zephyr/bluetooth/bluetooth.h>
#include <zephyr/bluetooth/conn.h>
#include <zephyr/bluetooth/gatt.h>
#include <zephyr/bluetooth/hci.h>
#include <zephyr/bluetooth/hci_vs.h>
#include <zephyr/bluetooth/uuid.h>
#include <zephyr/kernel.h>
#include <zephyr/logging/log.h>
#include <zephyr/sys/byteorder.h>

#include "codec.h"
#include "config.h"
#include "led.h"
#include "mic.h"
#include "transport.h"
#include "wdog_facade.h"

LOG_MODULE_REGISTER(diag_pcm, CONFIG_LOG_DEFAULT_LEVEL);

/* 1.50 s @ 16 kHz = 24,000 samples = 48,000 bytes per buffer (2 buffers = 96 KB) */
#define DIAG_SAMPLES 24000u
#define DIAG_BYTES   (DIAG_SAMPLES * sizeof(int16_t))

static int16_t diag_buf_f1[DIAG_SAMPLES];
static int16_t diag_buf_f2[DIAG_SAMPLES];

static int16_t *volatile diag_cap_target = NULL;
static volatile uint32_t diag_cap_pos = 0;
static volatile bool diag_cap_active = false;
static volatile bool diag_opus_enabled = false;
static volatile bool diag_ble_tx_enabled = false;

static volatile uint8_t diag_pending_cmd = 0;
static volatile int8_t diag_selected_tx_pwr = 0;
static volatile uint8_t diag_tx_pwr_err = 0;

static K_SEM_DEFINE(diag_cap_done_sem, 0, 1);
static K_SEM_DEFINE(diag_cmd_sem, 0, 1);

/* Diagnostic GATT service: 44494147-0000-1000-8000-00805F9B34FB ("DIAG") */
static struct bt_uuid_128 diag_svc_uuid =
    BT_UUID_INIT_128(BT_UUID_128_ENCODE(0x44494147, 0x0000, 0x1000, 0x8000, 0x00805F9B34FB));
static struct bt_uuid_128 diag_info_uuid =
    BT_UUID_INIT_128(BT_UUID_128_ENCODE(0x44494147, 0x0001, 0x1000, 0x8000, 0x00805F9B34FB));
static struct bt_uuid_128 diag_cmd_uuid =
    BT_UUID_INIT_128(BT_UUID_128_ENCODE(0x44494147, 0x0002, 0x1000, 0x8000, 0x00805F9B34FB));
static struct bt_uuid_128 diag_data_uuid =
    BT_UUID_INIT_128(BT_UUID_128_ENCODE(0x44494147, 0x0003, 0x1000, 0x8000, 0x00805F9B34FB));

struct __packed diag_info_pkt {
    uint16_t conn_interval;   /* in 1.25 ms units */
    uint8_t tx_phy;           /* 1=1M, 2=2M, 4=Coded */
    uint8_t rx_phy;
    uint16_t tx_max_len;      /* DLE TX octets */
    uint16_t rx_max_len;      /* DLE RX octets */
    uint16_t att_mtu;
    uint16_t mic_buf_samples; /* 1600 (100ms) or 320 (20ms) */
    uint8_t dcdc_en;
    uint8_t dcdc_hv_en;
    uint8_t mic_h0h1;
    uint8_t capture_active;
    int8_t tx_power_dbm;
    uint8_t tx_power_err;
    uint32_t diag_samples;
};

static ssize_t diag_info_read(struct bt_conn *conn,
                              const struct bt_gatt_attr *attr,
                              void *buf,
                              uint16_t len,
                              uint16_t offset)
{
    struct diag_info_pkt p;
    memset(&p, 0, sizeof(p));

    struct bt_conn_info info = {0};
    if (conn && bt_conn_get_info(conn, &info) == 0) {
        p.conn_interval = info.le.interval;
        if (info.le.phy) {
            p.tx_phy = info.le.phy->tx_phy;
            p.rx_phy = info.le.phy->rx_phy;
        }
        if (info.le.data_len) {
            p.tx_max_len = info.le.data_len->tx_max_len;
            p.rx_max_len = info.le.data_len->rx_max_len;
        }
    }
    p.att_mtu = conn ? bt_gatt_get_mtu(conn) : 0;
    p.mic_buf_samples = mic_get_buffer_samples();
    p.dcdc_en = (uint8_t)(NRF_POWER->DCDCEN & 1u);
    p.dcdc_hv_en = (uint8_t)(NRF_POWER->DCDCEN0 & 1u);
    p.mic_h0h1 = mic_get_pwr_drive() ? 1u : 0u;
    p.capture_active = diag_cap_active ? 1u : 0u;
    p.tx_power_dbm = diag_selected_tx_pwr;
    p.tx_power_err = diag_tx_pwr_err;
    p.diag_samples = DIAG_SAMPLES;

    return bt_gatt_attr_read(conn, attr, buf, len, offset, &p, sizeof(p));
}

static ssize_t diag_cmd_write(struct bt_conn *conn,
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
    diag_pending_cmd = ((const uint8_t *)buf)[0];
    k_sem_give(&diag_cmd_sem);
    return len;
}

static void diag_data_ccc_changed(const struct bt_gatt_attr *attr, uint16_t value)
{
    ARG_UNUSED(attr);
    ARG_UNUSED(value);
}

static struct bt_gatt_attr diag_attrs[] = {
    BT_GATT_PRIMARY_SERVICE(&diag_svc_uuid),
    BT_GATT_CHARACTERISTIC(&diag_info_uuid.uuid,
                           BT_GATT_CHRC_READ,
                           BT_GATT_PERM_READ,
                           diag_info_read,
                           NULL,
                           NULL),
    BT_GATT_CHARACTERISTIC(&diag_cmd_uuid.uuid,
                           BT_GATT_CHRC_WRITE | BT_GATT_CHRC_WRITE_WITHOUT_RESP,
                           BT_GATT_PERM_WRITE,
                           NULL,
                           diag_cmd_write,
                           NULL),
    BT_GATT_CHARACTERISTIC(&diag_data_uuid.uuid,
                           BT_GATT_CHRC_NOTIFY,
                           BT_GATT_PERM_NONE,
                           NULL,
                           NULL,
                           NULL),
    BT_GATT_CCC(diag_data_ccc_changed, BT_GATT_PERM_READ | BT_GATT_PERM_WRITE),
};

static struct bt_gatt_service diag_service = BT_GATT_SERVICE(diag_attrs);

static void diag_mic_handler(int16_t *buffer)
{
    uint16_t n = mic_last_released_samples();

    if (diag_cap_active && diag_cap_target != NULL) {
        uint32_t pos = diag_cap_pos;
        uint32_t rem = (pos < DIAG_SAMPLES) ? (DIAG_SAMPLES - pos) : 0;
        uint32_t take = (n < rem) ? n : rem;
        if (take > 0) {
            memcpy(&diag_cap_target[pos], buffer, take * sizeof(int16_t));
            pos += take;
            diag_cap_pos = pos;
        }
        if (pos >= DIAG_SAMPLES) {
            diag_cap_active = false;
            k_sem_give(&diag_cap_done_sem);
        }
    }

    if (diag_opus_enabled) {
        (void)codec_receive_pcm(buffer, n);
    }
}

static void diag_codec_handler(uint8_t *data, size_t len)
{
    if (diag_ble_tx_enabled) {
        (void)broadcast_audio_packets(data, len);
    }
}

static void diag_capture_sync(int16_t *target)
{
    k_sem_reset(&diag_cap_done_sem);
    diag_cap_target = target;
    diag_cap_pos = 0;
    __DMB();
    diag_cap_active = true;

    while (diag_cap_active) {
        watchdog_feed();
        k_sem_take(&diag_cap_done_sem, K_MSEC(200));
    }
}

static uint32_t fnv1a_32(const uint8_t *data, uint32_t len)
{
    uint32_t h = 2166136261u;
    for (uint32_t i = 0; i < len; i++) {
        h ^= data[i];
        h *= 16777619u;
    }
    return h;
}

static void diag_set_conn_tx_power(struct bt_conn *conn, int8_t dbm)
{
    if (!conn) {
        diag_tx_pwr_err = 0xFF;
        return;
    }
    uint16_t handle = 0;
    int err = bt_hci_get_conn_handle(conn, &handle);
    if (err) {
        diag_tx_pwr_err = 1;
        return;
    }
    struct net_buf *buf = bt_hci_cmd_create(BT_HCI_OP_VS_WRITE_TX_POWER_LEVEL,
                                            sizeof(struct bt_hci_cp_vs_write_tx_power_level));
    if (!buf) {
        diag_tx_pwr_err = 2;
        return;
    }
    struct bt_hci_cp_vs_write_tx_power_level *cp = net_buf_add(buf, sizeof(*cp));
    cp->handle_type = BT_HCI_VS_LL_HANDLE_TYPE_CONN;
    cp->handle = sys_cpu_to_le16(handle);
    cp->tx_power_level = dbm;

    struct net_buf *rsp = NULL;
    err = bt_hci_cmd_send_sync(BT_HCI_OP_VS_WRITE_TX_POWER_LEVEL, buf, &rsp);
    if (err) {
        diag_tx_pwr_err = (uint8_t)(-err);
        return;
    }
    struct bt_hci_rp_vs_write_tx_power_level *rp = (void *)rsp->data;
    diag_tx_pwr_err = rp->status;
    diag_selected_tx_pwr = rp->selected_tx_power;
    net_buf_unref(rsp);
}

static void diag_stream_buffer(const int16_t *samples)
{
    struct bt_conn *conn = get_current_connection();
    if (!conn) {
        return;
    }
    conn = bt_conn_ref(conn);

    const uint8_t *raw = (const uint8_t *)samples;
    uint16_t mtu = bt_gatt_get_mtu(conn);
    uint32_t chunk = (mtu > 16) ? ((uint32_t)(mtu - 8) & ~1u) : 20u;
    if (chunk > 180u) {
        chunk = 180u;
    }

    static uint8_t pkt[184];
    uint32_t off = 0;
    while (off < DIAG_BYTES) {
        watchdog_feed();
        uint32_t n = DIAG_BYTES - off;
        if (n > chunk) {
            n = chunk;
        }
        sys_put_le32(off, pkt);
        memcpy(pkt + 4, raw + off, n);

        int retries = 0;
        while (retries < 100) {
            int err = bt_gatt_notify(conn, &diag_service.attrs[6], pkt, n + 4);
            if (err == 0) {
                break;
            }
            k_msleep(2);
            retries++;
        }
        if (retries >= 100) {
            break;
        }
        off += n;
    }

    /* EOF packet: 0xFFFFFFFF + FNV-1a checksum + total byte length */
    uint8_t eof[12];
    sys_put_le32(0xFFFFFFFFu, eof);
    sys_put_le32(fnv1a_32(raw, DIAG_BYTES), eof + 4);
    sys_put_le32(DIAG_BYTES, eof + 8);
    for (int r = 0; r < 50; r++) {
        if (bt_gatt_notify(conn, &diag_service.attrs[6], eof, sizeof(eof)) == 0) {
            break;
        }
        k_msleep(5);
    }

    bt_conn_unref(conn);
}

void diag_pcm_run(void)
{
    /* Keep all LEDs OFF during silent offline captures */
    set_led_red(false);
    set_led_green(false);
    set_led_blue(false);

    /* Ensure baseline DCDC ON + S0S1 + 100ms before starting mic */
    NRF_POWER->DCDCEN = 1;
    NRF_POWER->DCDCEN0 = 1;
    mic_set_buffer_samples(1600);

    set_mic_callback(diag_mic_handler);
    if (mic_start() != 0) {
        while (1) {
            set_led_red(true);
            k_msleep(200);
            set_led_red(false);
            k_msleep(200);
            watchdog_feed();
        }
    }

    /* 1.0s PDM bias & decimation settle (BLE OFF, Opus OFF) */
    for (int i = 0; i < 10; i++) {
        watchdog_feed();
        k_msleep(100);
    }

    /* Phase F1: PDM only (Opus OFF, BLE OFF) -> 1.50s raw PCM in diag_buf_f1 */
    diag_opus_enabled = false;
    diag_ble_tx_enabled = false;
    diag_capture_sync(diag_buf_f1);

    /* Start Opus codec thread (BLE still 100% OFF!) */
    set_codec_callback(diag_codec_handler);
    (void)codec_start();
    diag_opus_enabled = true;

    /* 0.3s settle for Opus thread */
    for (int i = 0; i < 3; i++) {
        watchdog_feed();
        k_msleep(100);
    }

    /* Phase F2: PDM + Opus ON (BLE still 100% OFF!) -> 1.50s pre-Opus raw PCM in diag_buf_f2 */
    diag_capture_sync(diag_buf_f2);

    /* Both F1 and F2 are now frozen in RAM! Start BLE transport + Diag GATT service */
    diag_ble_tx_enabled = true;
    if (transport_start() == 0) {
        bt_gatt_service_register(&diag_service);
    }

    /* Single brief green blink = F1 & F2 captured, BLE ready ("Omi Diag") */
    set_led_green(true);
    k_msleep(200);
    set_led_green(false);

    while (1) {
        watchdog_feed();
        if (k_sem_take(&diag_cmd_sem, K_MSEC(300)) != 0) {
            continue;
        }
        uint8_t cmd = diag_pending_cmd;
        diag_pending_cmd = 0;

        switch (cmd) {
        case 0x01:
            diag_stream_buffer(diag_buf_f1);
            break;
        case 0x02:
            diag_stream_buffer(diag_buf_f2);
            break;
        case 0x03:
            /* Capture 1.50s pre-Opus raw PCM into diag_buf_f1 (while live BLE runs) */
            diag_capture_sync(diag_buf_f1);
            break;
        case 0x10:
            NRF_POWER->DCDCEN = 0;
            NRF_POWER->DCDCEN0 = 0;
            break;
        case 0x11:
            NRF_POWER->DCDCEN = 1;
            NRF_POWER->DCDCEN0 = 1;
            break;
        case 0x12:
            mic_set_pwr_drive(true);
            break;
        case 0x13:
            mic_set_pwr_drive(false);
            break;
        case 0x20:
            mic_set_buffer_samples(1600);
            break;
        case 0x21:
            mic_set_buffer_samples(320);
            break;
        case 0x30: {
            struct bt_conn *c = get_current_connection();
            if (c) {
                c = bt_conn_ref(c);
                diag_set_conn_tx_power(c, 8);
                bt_conn_unref(c);
            }
            break;
        }
        case 0x31: {
            struct bt_conn *c = get_current_connection();
            if (c) {
                c = bt_conn_ref(c);
                diag_set_conn_tx_power(c, 0);
                bt_conn_unref(c);
            }
            break;
        }
        case 0x32: {
            struct bt_conn *c = get_current_connection();
            if (c) {
                c = bt_conn_ref(c);
                diag_set_conn_tx_power(c, -8);
                bt_conn_unref(c);
            }
            break;
        }
        default:
            break;
        }
    }
}

#endif /* CONFIG_OMI_DIAG_PCM */
