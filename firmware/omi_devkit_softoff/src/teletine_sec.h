#ifndef TELETINE_SEC_H
#define TELETINE_SEC_H

#include <stdbool.h>
#include <zephyr/bluetooth/conn.h>
#include <zephyr/bluetooth/gatt.h>

/*
 * Yuyin-compatible control service (MIT, adapted from Yuyin © 2026 Mingyang).
 * Encrypted read returns {proto=1, owned}; write 0x01 unbinds the current owner.
 */
#define TELETINE_CTRL_SERVICE_UUID BT_UUID_128_ENCODE(0x5975796E, 0x0000, 0x4000, 0x8000, 0x000000000000)
#define TELETINE_CTRL_CHAR_UUID    BT_UUID_128_ENCODE(0x5975796E, 0x0001, 0x4000, 0x8000, 0x000000000000)
#define TELETINE_CMD_UNBIND        0x01

#if IS_ENABLED(CONFIG_TELETINE_BLE_SECURITY)
#define TELETINE_PERM_READ  BT_GATT_PERM_READ_ENCRYPT
#define TELETINE_PERM_WRITE BT_GATT_PERM_WRITE_ENCRYPT
#else
#define TELETINE_PERM_READ  BT_GATT_PERM_READ
#define TELETINE_PERM_WRITE BT_GATT_PERM_WRITE
#endif

int teletine_sec_after_bt_enable(void);
int teletine_sec_adv_start(void);
bool teletine_sec_link_secure(struct bt_conn *conn);

#endif /* TELETINE_SEC_H */
