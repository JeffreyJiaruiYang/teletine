#include "transport.h"

#include <zephyr/bluetooth/bluetooth.h>
#include <zephyr/bluetooth/gatt.h>
#include <zephyr/bluetooth/hci.h>
#include <zephyr/bluetooth/l2cap.h>
#include <zephyr/bluetooth/services/bas.h>
#include <zephyr/bluetooth/uuid.h>
#include <zephyr/drivers/gpio.h>
#include <zephyr/drivers/sensor.h>
#include <zephyr/kernel.h>
#include <zephyr/logging/log.h>
#include <zephyr/sys/atomic.h>
#include <zephyr/sys/byteorder.h>
#include <zephyr/sys/ring_buffer.h>

#include "config.h"
#include "utils.h"
// #include "nfc.h"
#include "button.h"
#include "lib/battery/battery.h"
#include "mic.h"
#include "sdcard.h"
#include "speaker.h"
#include "storage.h"
#include "teletine_sec.h"
// #include "friend.h"
LOG_MODULE_REGISTER(transport, CONFIG_LOG_DEFAULT_LEVEL);

#define MAX_STORAGE_BYTES 0xFFFF0000
extern bool is_connected;
extern volatile bool teletine_charging;
extern bool storage_is_on;
extern uint8_t file_count;
extern uint32_t file_num_array[2];
struct bt_conn *current_connection = NULL;
uint16_t current_mtu = 0;
uint16_t current_package_index = 0;

//
// Internal
//

struct k_mutex write_sdcard_mutex;
K_SEM_DEFINE(pusher_wake_sem, 0, 1);
static atomic_t connection_generation;

static ssize_t audio_data_write_handler(struct bt_conn *conn,
                                        const struct bt_gatt_attr *attr,
                                        const void *buf,
                                        uint16_t len,
                                        uint16_t offset,
                                        uint8_t flags);

static struct bt_conn_cb _callback_references;
static void audio_ccc_config_changed_handler(const struct bt_gatt_attr *attr, uint16_t value);
static ssize_t audio_data_read_characteristic(struct bt_conn *conn,
                                              const struct bt_gatt_attr *attr,
                                              void *buf,
                                              uint16_t len,
                                              uint16_t offset);
static ssize_t audio_codec_read_characteristic(struct bt_conn *conn,
                                               const struct bt_gatt_attr *attr,
                                               void *buf,
                                               uint16_t len,
                                               uint16_t offset);

static void dfu_ccc_config_changed_handler(const struct bt_gatt_attr *attr, uint16_t value);
static ssize_t dfu_control_point_write_handler(struct bt_conn *conn,
                                               const struct bt_gatt_attr *attr,
                                               const void *buf,
                                               uint16_t len,
                                               uint16_t offset,
                                               uint8_t flags);

//
// Service and Characteristic
//
// Audio service with UUID 19B10000-E8F2-537E-4F6C-D104768A1214
// exposes following characteristics:
// - Audio data (UUID 19B10001-E8F2-537E-4F6C-D104768A1214) to send audio data (read/notify)
// - Audio codec (UUID 19B10002-E8F2-537E-4F6C-D104768A1214) to send audio codec type (read)
// TODO: The current audio service UUID seems to come from old Intel sample code,
// we should change it to UUID 814b9b7c-25fd-4acd-8604-d28877beee6d
static struct bt_uuid_128 audio_service_uuid =
    BT_UUID_INIT_128(BT_UUID_128_ENCODE(0x19B10000, 0xE8F2, 0x537E, 0x4F6C, 0xD104768A1214));
static struct bt_uuid_128 audio_characteristic_data_uuid =
    BT_UUID_INIT_128(BT_UUID_128_ENCODE(0x19B10001, 0xE8F2, 0x537E, 0x4F6C, 0xD104768A1214));
static struct bt_uuid_128 audio_characteristic_format_uuid =
    BT_UUID_INIT_128(BT_UUID_128_ENCODE(0x19B10002, 0xE8F2, 0x537E, 0x4F6C, 0xD104768A1214));
static struct bt_uuid_128 audio_characteristic_speaker_uuid =
    BT_UUID_INIT_128(BT_UUID_128_ENCODE(0x19B10003, 0xE8F2, 0x537E, 0x4F6C, 0xD104768A1214));

// Opt in per connection. A legacy receiver still sees ordinary Omi frames.
static atomic_t audio_mode;
static atomic_t audio_epoch;
static atomic_t ptt_pressed;

void audio_set_ptt(bool pressed)
{
    atomic_set(&ptt_pressed, pressed);
}

bool audio_ptt(void)
{
    return atomic_get(&ptt_pressed);
}

uint16_t audio_session(void)
{
    return (uint16_t)atomic_get(&audio_epoch);
}

static ssize_t audio_batch_write(struct bt_conn *conn, const struct bt_gatt_attr *attr,
                                 const void *buf, uint16_t len, uint16_t offset, uint8_t flags)
{
    const uint8_t *cmd = buf;
    if (offset || len != 3 || cmd[0] != 'T' || cmd[1] != 'B' || cmd[2] > 2) {
        return BT_GATT_ERR(BT_ATT_ERR_VALUE_NOT_ALLOWED);
    }
    if (cmd[2] == 2 && bt_gatt_get_mtu(conn) < 128) {
        return BT_GATT_ERR(BT_ATT_ERR_VALUE_NOT_ALLOWED);
    }
    if (atomic_set(&audio_mode, cmd[2]) != cmd[2]) {
        atomic_inc(&audio_epoch);
        k_sem_give(&pusher_wake_sem);
    }
    return len;
}

static struct bt_gatt_attr audio_service_attr[] = {
    BT_GATT_PRIMARY_SERVICE(&audio_service_uuid),
    BT_GATT_CHARACTERISTIC(&audio_characteristic_data_uuid.uuid,
                           BT_GATT_CHRC_READ | BT_GATT_CHRC_NOTIFY,
                           TELETINE_PERM_READ,
                           audio_data_read_characteristic,
                           NULL,
                           NULL),
    BT_GATT_CCC(audio_ccc_config_changed_handler, TELETINE_PERM_READ | TELETINE_PERM_WRITE),
    BT_GATT_CHARACTERISTIC(&audio_characteristic_format_uuid.uuid,
                           BT_GATT_CHRC_READ | BT_GATT_CHRC_WRITE,
                           TELETINE_PERM_READ | TELETINE_PERM_WRITE,
                           audio_codec_read_characteristic,
                           audio_batch_write,
                           NULL),
#ifdef CONFIG_OMI_ENABLE_SPEAKER
    BT_GATT_CHARACTERISTIC(&audio_characteristic_speaker_uuid.uuid,
                           BT_GATT_CHRC_WRITE | BT_GATT_CHRC_NOTIFY,
                           TELETINE_PERM_WRITE,
                           NULL,
                           audio_data_write_handler,
                           NULL),
    BT_GATT_CCC(audio_ccc_config_changed_handler, TELETINE_PERM_READ | TELETINE_PERM_WRITE), //
#endif

};

static struct bt_gatt_service audio_service = BT_GATT_SERVICE(audio_service_attr);

// Nordic Legacy DFU service with UUID 00001530-1212-EFDE-1523-785FEABCD123
// exposes following characteristics:
// - Control point (UUID 00001531-1212-EFDE-1523-785FEABCD123) to start the OTA update process (write/notify)
static struct bt_uuid_128 dfu_service_uuid =
    BT_UUID_INIT_128(BT_UUID_128_ENCODE(0x00001530, 0x1212, 0xEFDE, 0x1523, 0x785FEABCD123));
static struct bt_uuid_128 dfu_control_point_uuid =
    BT_UUID_INIT_128(BT_UUID_128_ENCODE(0x00001531, 0x1212, 0xEFDE, 0x1523, 0x785FEABCD123));

static struct bt_gatt_attr dfu_service_attr[] = {
    BT_GATT_PRIMARY_SERVICE(&dfu_service_uuid),
    BT_GATT_CHARACTERISTIC(&dfu_control_point_uuid.uuid,
                           BT_GATT_CHRC_WRITE | BT_GATT_CHRC_NOTIFY,
                           TELETINE_PERM_WRITE,
                           NULL,
                           dfu_control_point_write_handler,
                           NULL),
    BT_GATT_CCC(dfu_ccc_config_changed_handler, TELETINE_PERM_READ | TELETINE_PERM_WRITE),
};

static struct bt_gatt_service dfu_service = BT_GATT_SERVICE(dfu_service_attr);
// 6-Axis IMU (LSM6DS3TR-C) 100 Hz batched BLE stream for fidget-slider fusion detection.
// Packet layout (124 bytes, little-endian, sent every 100 ms when subscribed):
//   uint16_t seq;      // rolling packet counter
//   uint8_t  rate_hz;  // 100
//   uint8_t  count;    // 10 samples per packet
//   int16_t  samples[10][6]; // [ax, ay, az (mg), gx, gy, gz (0.1 deg/s)]
#define IMU_RATE_HZ 100
#define IMU_BATCH_COUNT 10
#define IMU_SAMPLE_MS 10

struct __packed imu_sample_i16 {
    int16_t ax, ay, az; // milli-g (1000 = 1 g)
    int16_t gx, gy, gz; // 0.1 deg/s (100 = 10.0 deg/s)
};

struct __packed imu_batch_pkt {
    uint16_t seq;
    uint8_t rate_hz;
    uint8_t count;
    struct imu_sample_i16 samples[IMU_BATCH_COUNT];
};

static const struct device *lsm6dsl_dev;
static volatile bool accel_ready = false;
static volatile bool accel_subscribed = false;
static bool imu_powered = false; // sampler thread only (and accel_start before it runs)
static K_SEM_DEFINE(imu_wake_sem, 0, 1);
static K_THREAD_STACK_DEFINE(imu_stack, 1536);
static struct k_thread imu_thread_data;

static struct bt_uuid_128 accel_uuid =
    BT_UUID_INIT_128(BT_UUID_128_ENCODE(0x32403790, 0x0000, 0x1000, 0x7450, 0xBF445E5829A2));
static struct bt_uuid_128 accel_uuid_x =
    BT_UUID_INIT_128(BT_UUID_128_ENCODE(0x32403791, 0x0000, 0x1000, 0x7450, 0xBF445E5829A2));

static void accel_ccc_config_changed_handler(const struct bt_gatt_attr *attr, uint16_t value);
static ssize_t accel_data_read_characteristic(struct bt_conn *conn,
                                              const struct bt_gatt_attr *attr,
                                              void *buf,
                                              uint16_t len,
                                              uint16_t offset);

static struct bt_gatt_attr accel_service_attr[] = {
    BT_GATT_PRIMARY_SERVICE(&accel_uuid),
    BT_GATT_CHARACTERISTIC(&accel_uuid_x.uuid,
                           BT_GATT_CHRC_READ | BT_GATT_CHRC_NOTIFY,
                           TELETINE_PERM_READ,
                           accel_data_read_characteristic,
                           NULL,
                           NULL),
    BT_GATT_CCC(accel_ccc_config_changed_handler, TELETINE_PERM_READ | TELETINE_PERM_WRITE),
};
static struct bt_gatt_service accel_service = BT_GATT_SERVICE(accel_service_attr);

static ssize_t accel_data_read_characteristic(struct bt_conn *conn,
                                              const struct bt_gatt_attr *attr,
                                              void *buf,
                                              uint16_t len,
                                              uint16_t offset)
{
    uint8_t info[3] = {6, IMU_RATE_HZ, IMU_BATCH_COUNT}; // 6-axis, 100 Hz, 10 samples/pkt
    return bt_gatt_attr_read(conn, attr, buf, len, offset, info, sizeof(info));
}

static inline int16_t clamp_i16(int32_t v)
{
    if (v > 32767) return 32767;
    if (v < -32768) return -32768;
    return (int16_t)v;
}

static inline int16_t ms2_to_mg(const struct sensor_value *v)
{
    double val = sensor_value_to_double(v);
    return clamp_i16((int32_t)(val * (1000.0 / 9.80665) + (val >= 0 ? 0.5 : -0.5)));
}

static inline int16_t rads_to_ddeg(const struct sensor_value *v)
{
    double val = sensor_value_to_double(v);
    return clamp_i16((int32_t)(val * (1800.0 / 3.141592653589793) + (val >= 0 ? 0.5 : -0.5)));
}

static void imu_set_power(bool on)
{
    struct sensor_value odr = {.val1 = on ? 104 : 0, .val2 = 0};
    int a = sensor_attr_set(lsm6dsl_dev, SENSOR_CHAN_ACCEL_XYZ, SENSOR_ATTR_SAMPLING_FREQUENCY, &odr);
    int g = sensor_attr_set(lsm6dsl_dev, SENSOR_CHAN_GYRO_XYZ, SENSOR_ATTR_SAMPLING_FREQUENCY, &odr);
    if (a == 0 && g == 0) {
        imu_powered = on;
        LOG_INF("IMU %s", on ? "on (104 Hz)" : "power-down");
    } else {
        LOG_WRN("IMU power %d failed: %d %d", on, a, g);
    }
}

static void imu_sampler_thread(void *p1, void *p2, void *p3)
{
    ARG_UNUSED(p1);
    ARG_UNUSED(p2);
    ARG_UNUSED(p3);

    struct imu_batch_pkt pkt;
    struct sensor_value acc[3], gyr[3];
    uint16_t seq = 0;

    while (1) {
        if (!accel_ready || !accel_subscribed || !is_connected) {
            // Nobody listening: put accel + gyro into power-down (ODR 0) instead
            // of letting them sample at 104 Hz all day.
            if (imu_powered && accel_ready) {
                imu_set_power(false);
            }
            k_sem_take(&imu_wake_sem, K_MSEC(200));
            continue;
        }
        if (!imu_powered) {
            imu_set_power(true);
            k_msleep(30); // gyro needs a moment before the first valid sample
        }
        pkt.seq = seq++;
        pkt.rate_hz = IMU_RATE_HZ;
        pkt.count = IMU_BATCH_COUNT;

        bool ok = true;
        int64_t next_ms = k_uptime_get();
        for (int i = 0; i < IMU_BATCH_COUNT; i++) {
            if (!accel_subscribed || !is_connected) {
                ok = false;
                break;
            }
            if (sensor_sample_fetch(lsm6dsl_dev) == 0 &&
                sensor_channel_get(lsm6dsl_dev, SENSOR_CHAN_ACCEL_XYZ, acc) == 0 &&
                sensor_channel_get(lsm6dsl_dev, SENSOR_CHAN_GYRO_XYZ, gyr) == 0) {
                pkt.samples[i].ax = ms2_to_mg(&acc[0]);
                pkt.samples[i].ay = ms2_to_mg(&acc[1]);
                pkt.samples[i].az = ms2_to_mg(&acc[2]);
                pkt.samples[i].gx = rads_to_ddeg(&gyr[0]);
                pkt.samples[i].gy = rads_to_ddeg(&gyr[1]);
                pkt.samples[i].gz = rads_to_ddeg(&gyr[2]);
            } else {
                memset(&pkt.samples[i], 0, sizeof(pkt.samples[i]));
            }
            next_ms += IMU_SAMPLE_MS;
            int64_t rem = next_ms - k_uptime_get();
            if (rem > 0) {
                k_msleep((int32_t)rem);
            }
        }
        if (ok && accel_subscribed && is_connected && current_connection != NULL) {
            struct bt_conn *conn = bt_conn_ref(current_connection);
            if (conn) {
                if (teletine_sec_link_secure(conn)) {
                    (void)bt_gatt_notify(conn, &accel_service.attrs[1], &pkt, sizeof(pkt));
                }
                bt_conn_unref(conn);
            }
        }
    }
}

struct gpio_dt_spec accel_gpio_pin = {.port = DEVICE_DT_GET(DT_NODELABEL(gpio1)),
                                      .pin = 8,
                                      .dt_flags = GPIO_INT_DISABLE};

static void accel_ccc_config_changed_handler(const struct bt_gatt_attr *attr, uint16_t value)
{
    accel_subscribed = (value == BT_GATT_CCC_NOTIFY);
    if (accel_subscribed) {
        LOG_INF("IMU client subscribed");
        k_sem_give(&imu_wake_sem);
    } else {
        LOG_INF("IMU client unsubscribed");
    }
}

int accel_start(void)
{
    struct sensor_value odr_attr = {.val1 = 104, .val2 = 0};
    struct sensor_value acc_fs = {.val1 = 78, .val2 = 453200};  // +/- 8 g in m/s^2
    struct sensor_value gyr_fs = {.val1 = 17, .val2 = 453292};  // +/- 1000 deg/s in rad/s

    if (gpio_is_ready_dt(&accel_gpio_pin)) {
        gpio_pin_configure_dt(&accel_gpio_pin, GPIO_OUTPUT_ACTIVE);
        gpio_pin_set_dt(&accel_gpio_pin, 1);
    }
    k_msleep(30);

    lsm6dsl_dev = DEVICE_DT_GET_ONE(st_lsm6dsl);
    if (lsm6dsl_dev == NULL || !device_is_ready(lsm6dsl_dev)) {
        LOG_ERR("LSM6DSL device not ready");
        return -ENODEV;
    }

    (void)sensor_attr_set(lsm6dsl_dev, SENSOR_CHAN_ACCEL_XYZ, SENSOR_ATTR_FULL_SCALE, &acc_fs);
    (void)sensor_attr_set(lsm6dsl_dev, SENSOR_CHAN_GYRO_XYZ, SENSOR_ATTR_FULL_SCALE, &gyr_fs);

    if (sensor_attr_set(lsm6dsl_dev, SENSOR_CHAN_ACCEL_XYZ, SENSOR_ATTR_SAMPLING_FREQUENCY, &odr_attr) < 0) {
        LOG_ERR("Failed to set accel ODR");
        return -EIO;
    }
    if (sensor_attr_set(lsm6dsl_dev, SENSOR_CHAN_GYRO_XYZ, SENSOR_ATTR_SAMPLING_FREQUENCY, &odr_attr) < 0) {
        LOG_ERR("Failed to set gyro ODR");
        return -EIO;
    }
    if (sensor_sample_fetch(lsm6dsl_dev) < 0) {
        LOG_ERR("Initial IMU fetch failed");
        return -EIO;
    }
    // Sensor verified; stay powered down until the phone subscribes.
    imu_powered = true;
    imu_set_power(false);

    accel_ready = true;
    k_thread_create(&imu_thread_data,
                    imu_stack,
                    K_THREAD_STACK_SIZEOF(imu_stack),
                    imu_sampler_thread,
                    NULL, NULL, NULL,
                    K_PRIO_PREEMPT(8),
                    0,
                    K_NO_WAIT);
    LOG_INF("LSM6DSL 6-axis IMU ready (power-down until subscribed; 104 Hz, +/-8g, +/-1000dps)");
    return 0;
}
// Advertisement data
static const struct bt_data bt_ad[] = {
    BT_DATA_BYTES(BT_DATA_FLAGS, (BT_LE_AD_GENERAL | BT_LE_AD_NO_BREDR)),
    BT_DATA(BT_DATA_UUID128_ALL, audio_service_uuid.val, sizeof(audio_service_uuid.val)),
    BT_DATA(BT_DATA_NAME_COMPLETE, CONFIG_BT_DEVICE_NAME, sizeof(CONFIG_BT_DEVICE_NAME) - 1),
};

// Scan response data
static const struct bt_data bt_sd[] = {
    BT_DATA_BYTES(BT_DATA_UUID16_ALL, BT_UUID_16_ENCODE(BT_UUID_DIS_VAL)),
    BT_DATA(BT_DATA_UUID128_ALL, dfu_service_uuid.val, sizeof(dfu_service_uuid.val)),
};

//
// State and Characteristics
//

static void audio_ccc_config_changed_handler(const struct bt_gatt_attr *attr, uint16_t value)
{
    if (value == BT_GATT_CCC_NOTIFY) {
        LOG_INF("Client subscribed for notifications");
    } else if (value == 0) {
        LOG_INF("Client unsubscribed from notifications");
    } else {
        LOG_INF("Invalid CCC value: %u", value);
    }
    k_sem_give(&pusher_wake_sem);
}

static ssize_t audio_data_read_characteristic(struct bt_conn *conn,
                                              const struct bt_gatt_attr *attr,
                                              void *buf,
                                              uint16_t len,
                                              uint16_t offset)
{
    LOG_DBG("audio_data_read_characteristic");
    return bt_gatt_attr_read(conn, attr, buf, len, offset, NULL, 0);
}

static ssize_t audio_codec_read_characteristic(struct bt_conn *conn,
                                               const struct bt_gatt_attr *attr,
                                               void *buf,
                                               uint16_t len,
                                               uint16_t offset)
{
    uint8_t value[1] = {CODEC_ID};
    LOG_DBG("audio_codec_read_characteristic %d", CODEC_ID);
    return bt_gatt_attr_read(conn, attr, buf, len, offset, value, sizeof(value));
}

static ssize_t audio_data_write_handler(struct bt_conn *conn,
                                        const struct bt_gatt_attr *attr,
                                        const void *buf,
                                        uint16_t len,
                                        uint16_t offset,
                                        uint8_t flags)
{
    uint16_t amount = 400;
    int16_t *int16_buf = (int16_t *) buf;
    uint8_t *data = (uint8_t *) buf;
    bt_gatt_notify(conn, attr, &amount, sizeof(amount));
    amount = speak(len, buf);
    return len;
}

//
// DFU Service Handlers
//

static void dfu_ccc_config_changed_handler(const struct bt_gatt_attr *attr, uint16_t value)
{
    if (value == BT_GATT_CCC_NOTIFY) {
        LOG_INF("Client subscribed for notifications");
    } else if (value == 0) {
        LOG_INF("Client unsubscribed from notifications");
    } else {
        LOG_INF("Invalid CCC value: %u", value);
    }
}

static ssize_t dfu_control_point_write_handler(struct bt_conn *conn,
                                               const struct bt_gatt_attr *attr,
                                               const void *buf,
                                               uint16_t len,
                                               uint16_t offset,
                                               uint8_t flags)
{
    LOG_INF("dfu_control_point_write_handler");
    if (len == 1 && ((uint8_t *) buf)[0] == 0x06) {
        NRF_POWER->GPREGRET = 0xA8;
        NVIC_SystemReset();
    } else if (len == 2 && ((uint8_t *) buf)[0] == 0x01) {
        uint8_t notification_value = 0x10;
        bt_gatt_notify(conn, attr, &notification_value, sizeof(notification_value));

        NRF_POWER->GPREGRET = 0xA8;
        NVIC_SystemReset();
    }
    return len;
}

//
// Battery Service Handlers
//

#define BATTERY_REFRESH_INTERVAL 10000 // 10 seconds

// Teletine power state: what the charger chip really says, so the phone no
// longer guesses "charging" from a rising percentage.
// Value: flags (bit0 USB power present, bit1 charging), millivolts (LE16).
static struct bt_uuid_128 power_service_uuid =
    BT_UUID_INIT_128(BT_UUID_128_ENCODE(0x54540000, 0x7454, 0x4000, 0x8000, 0x000000000001));
static struct bt_uuid_128 power_state_uuid =
    BT_UUID_INIT_128(BT_UUID_128_ENCODE(0x54540001, 0x7454, 0x4000, 0x8000, 0x000000000001));
static uint8_t power_state[3];

static ssize_t power_state_read(struct bt_conn *conn, const struct bt_gatt_attr *attr,
                                void *buf, uint16_t len, uint16_t offset)
{
    return bt_gatt_attr_read(conn, attr, buf, len, offset, power_state, sizeof(power_state));
}

static void power_ccc_changed(const struct bt_gatt_attr *attr, uint16_t value)
{
    ARG_UNUSED(attr);
    ARG_UNUSED(value);
}

BT_GATT_SERVICE_DEFINE(teletine_power_svc,
                       BT_GATT_PRIMARY_SERVICE(&power_service_uuid),
                       BT_GATT_CHARACTERISTIC(&power_state_uuid.uuid,
                                              BT_GATT_CHRC_READ | BT_GATT_CHRC_NOTIFY,
                                              TELETINE_PERM_READ,
                                              power_state_read, NULL, NULL),
                       BT_GATT_CCC(power_ccc_changed, TELETINE_PERM_READ | TELETINE_PERM_WRITE), );

static void update_power_state(uint16_t millivolt)
{
    const bool vbus = battery_vbus_present();
    const uint8_t flags = (vbus ? 0x01 : 0) | (vbus && teletine_charging ? 0x02 : 0);
    power_state[0] = flags;
    sys_put_le16(millivolt, &power_state[1]);
    if (is_connected && current_connection != NULL) {
        (void)bt_gatt_notify(current_connection, &teletine_power_svc.attrs[1], power_state, sizeof(power_state));
    }
}

void broadcast_battery_level(struct k_work *work_item);

K_WORK_DELAYABLE_DEFINE(battery_work, broadcast_battery_level);

void broadcast_battery_level(struct k_work *work_item)
{
    uint16_t battery_millivolt;
    uint8_t battery_percentage;
    if (battery_get_millivolt(&battery_millivolt) == 0 &&
        battery_get_percentage(&battery_percentage, battery_millivolt) == 0) {

        LOG_PRINTK("Battery at %d mV (capacity %d%%)\n", battery_millivolt, battery_percentage);

        // Use the Zephyr BAS function to set (and notify) the battery level
        update_power_state(battery_millivolt);
        int err = bt_bas_set_battery_level(battery_percentage);
        if (err) {
            LOG_ERR("Error updating battery level: %d", err);
        }
    } else {
        LOG_ERR("Failed to read battery level");
    }

    k_work_reschedule(&battery_work, K_MSEC(BATTERY_REFRESH_INTERVAL));
}

//
// Connection Callbacks
//

static void _transport_connected(struct bt_conn *conn, uint8_t err)
{
    struct bt_conn_info info = {0};
    storage_is_on = true;

    err = bt_conn_get_info(conn, &info);
    if (err) {
        LOG_ERR("Failed to get connection info (err %d)", err);
        bt_conn_unref(conn);
        return;
    }

    LOG_INF("bluetooth activated");

    if (current_connection != NULL) {
        bt_conn_unref(current_connection);
    }
    current_connection = bt_conn_ref(conn);
    current_mtu = info.le.data_len->tx_max_len;
    LOG_INF("Transport connected");
    LOG_DBG("Interval: %d, latency: %d, timeout: %d", info.le.interval, info.le.latency, info.le.timeout);
    LOG_DBG("TX PHY %s, RX PHY %s", phy2str(info.le.phy->tx_phy), phy2str(info.le.phy->rx_phy));
    LOG_DBG("LE data len updated: TX (len: %d time: %d) RX (len: %d time: %d)",
            info.le.data_len->tx_max_len,
            info.le.data_len->tx_max_time,
            info.le.data_len->rx_max_len,
            info.le.data_len->rx_max_time);

    k_work_schedule(&battery_work, K_MSEC(100)); // run immediately

    is_connected = true;
    atomic_inc(&audio_epoch);
    atomic_inc(&connection_generation);
    k_sem_give(&pusher_wake_sem);
}

static void _transport_disconnected(struct bt_conn *conn, uint8_t err)
{
    atomic_clear(&audio_mode);
    atomic_inc(&audio_epoch);
    is_connected = false;
    storage_is_on = false;
    accel_subscribed = false;

    LOG_INF("Transport disconnected");

    if (current_connection != NULL) {
        bt_conn_unref(current_connection);
        current_connection = NULL;
    }
    current_mtu = 0;
    k_sem_give(&pusher_wake_sem);
}

static bool _le_param_req(struct bt_conn *conn, struct bt_le_conn_param *param)
{
    LOG_INF("Transport connection parameters update request received.");
    LOG_DBG("Minimum interval: %d, Maximum interval: %d", param->interval_min, param->interval_max);
    LOG_DBG("Latency: %d, Timeout: %d", param->latency, param->timeout);

    return true;
}

static void _le_param_updated(struct bt_conn *conn, uint16_t interval, uint16_t latency, uint16_t timeout)
{
    LOG_INF("Connection parameters updated.");
    LOG_DBG("[ interval: %d, latency: %d, timeout: %d ]", interval, latency, timeout);
}

static void _le_phy_updated(struct bt_conn *conn, struct bt_conn_le_phy_info *param)
{
    // LOG_DBG("LE PHY updated: TX PHY %s, RX PHY %s",
    //        phy2str(param->tx_phy), phy2str(param->rx_phy));
}

static void _le_data_length_updated(struct bt_conn *conn, struct bt_conn_le_data_len_info *info)
{
    LOG_DBG("LE data len updated: TX (len: %d time: %d)"
            " RX (len: %d time: %d)",
            info->tx_max_len,
            info->tx_max_time,
            info->rx_max_len,
            info->rx_max_time);
    current_mtu = info->tx_max_len;
    k_sem_give(&pusher_wake_sem);
}

static struct bt_conn_cb _callback_references = {
    .connected = _transport_connected,
    .disconnected = _transport_disconnected,
    .le_param_req = _le_param_req,
    .le_param_updated = _le_param_updated,
    .le_phy_updated = _le_phy_updated,
    .le_data_len_updated = _le_data_length_updated,
};

//
// Ring Buffer
//

#define NET_BUFFER_HEADER_SIZE 3
// Queue records: length16, capture index16, session16, bitrate + PTT flag, Opus.
// Publish an entire record with one put. Only the pusher consumes records.
#define RING_BUFFER_HEADER_SIZE 7
static uint8_t tx_queue[AUDIO_TX_BYTES];
static uint8_t tx_buffer[CODEC_OUTPUT_MAX_BYTES + RING_BUFFER_HEADER_SIZE];
static uint8_t enqueue_record[sizeof(tx_buffer)];
static uint32_t tx_buffer_size;
static struct ring_buf ring_buf;
static bool tx_frame_pending;
static uint32_t tx_gatt_offset;
static uint8_t tx_gatt_index;
static atomic_t latest_frame;

// Codec thread only. Give the phone time to shorten the connection interval
// before sacrificing quality. Hysteresis avoids toggling at block boundaries.
uint8_t audio_target_kbps(void)
{
    static uint16_t session;
    static uint8_t rate;
    static int64_t quiet_since;
    const int64_t now = k_uptime_get();
    if (atomic_get(&audio_mode) != 2) {
        return 0;
    }
    if (session != audio_session() || !rate) {
        session = audio_session();
        rate = AUDIO_TOP_KBPS;
        quiet_since = now;
    }
    // Offline SenseVoice test: 20 kbps transcribes as well as 32 kbps with
    // ~37% fewer bytes on air; 16 kbps costs a little accuracy, 12 more.
    const uint32_t queued = ring_buf_size_get(&ring_buf);
    if (queued >= 4800) {
        rate = AUDIO_MIN_KBPS;
    } else if (queued >= 2400 && rate == AUDIO_TOP_KBPS) {
        rate = AUDIO_MID_KBPS;
    }
    if (queued > 500) {
        quiet_since = now;
    } else if (now - quiet_since >= 10000) {
        rate = rate == AUDIO_MIN_KBPS ? AUDIO_MID_KBPS : AUDIO_TOP_KBPS;
        quiet_since = now;
    }
    return rate;
}

static bool load_tx_frame(void)
{
    if (tx_frame_pending) {
        return true;
    }
    if (ring_buf_peek(&ring_buf, tx_buffer, RING_BUFFER_HEADER_SIZE) != RING_BUFFER_HEADER_SIZE) {
        return false;
    }
    tx_buffer_size = sys_get_le16(tx_buffer);
    ring_buf_get(&ring_buf, tx_buffer, RING_BUFFER_HEADER_SIZE + tx_buffer_size);
    tx_frame_pending = true;
    tx_gatt_offset = 0;
    tx_gatt_index = 0;
    return true;
}

static void consume_tx_frame(void)
{
    tx_frame_pending = false;
    tx_buffer_size = 0;
    tx_gatt_offset = 0;
    tx_gatt_index = 0;
}

//
// Pusher
//

// Thread
K_THREAD_STACK_DEFINE(pusher_stack, 4096);
static struct k_thread pusher_thread;
static uint16_t packet_next_index = 0;
static uint8_t pusher_temp_data[CODEC_OUTPUT_MAX_BYTES + NET_BUFFER_HEADER_SIZE];

// TB1: seq16, FF, count, [len8, payload]...
// TB2: seq16, FE, count, firstFrame16, queuedFrames8, kbps|PTT, [len8, payload]...
// Peek across wraparound, then dequeue only after a successful notification.
static uint16_t pack_audio_batch(uint16_t limit, uint16_t *bytes, bool adaptive)
{
    uint8_t peek[sizeof(pusher_temp_data) + 5 * RING_BUFFER_HEADER_SIZE];
    const uint32_t available = ring_buf_peek(&ring_buf, peek, sizeof(peek));
    uint16_t used = adaptive ? 8 : 4;
    uint16_t consumed = 0;
    uint8_t count = 0;
    uint16_t first = 0;
    while (count < 5 && consumed + RING_BUFFER_HEADER_SIZE <= available) {
        const uint8_t *record = peek + consumed;
        const uint16_t size = sys_get_le16(record);
        const uint16_t frame = sys_get_le16(record + 2);
        if (size > UINT8_MAX || used + 1 + size > limit ||
            consumed + RING_BUFFER_HEADER_SIZE + size > available ||
            sys_get_le16(record + 4) != audio_session() || record[6] != peek[6]) {
            break;
        }
        if (!count) {
            first = frame;
        } else if (adaptive && frame != (uint16_t)(first + count)) {
            break; // expose capture gaps at the next packet boundary
        }
        pusher_temp_data[used++] = size;
        memcpy(pusher_temp_data + used, record + RING_BUFFER_HEADER_SIZE, size);
        used += size;
        consumed += RING_BUFFER_HEADER_SIZE + size;
        count++;
    }
    if (count < (adaptive ? 1 : 2)) {
        return 0;
    }
    // Wait for the next microphone block only when another average frame
    // would fit. Never wait across a rate change, capture gap or PTT edge.
    if (adaptive && consumed == available && count < 5 && !(peek[6] & 0x80) &&
        used + 1 + (peek[6] * 5 / 2) <= limit) {
        static uint16_t held_frame;
        static int64_t deadline;
        int64_t now = k_uptime_get();
        if (held_frame != first) {
            held_frame = first;
            deadline = now + 110;
        }
        if (now < deadline) {
            k_sem_take(&pusher_wake_sem, K_MSEC(deadline - now));
            return 0;
        }
    }
    sys_put_le16(packet_next_index, pusher_temp_data);
    pusher_temp_data[2] = adaptive ? 0xfe : 0xff;
    pusher_temp_data[3] = count;
    if (adaptive) {
        sys_put_le16(first, pusher_temp_data + 4);
        uint16_t lag = (uint16_t)(atomic_get(&latest_frame) - first);
        pusher_temp_data[6] = MIN(lag, UINT8_MAX);
        pusher_temp_data[7] = peek[6];
    }
    *bytes = used;
    return consumed;
}

static bool push_to_gatt(struct bt_conn *conn)
{
    const uint16_t att = bt_gatt_get_mtu(conn);
    const uint16_t dle = current_mtu;
    if (att <= 6 || dle <= 10) {
        return false;
    }
    const int mode = atomic_get(&audio_mode);
    uint16_t limit = MIN(att - 3, dle - 7);
    if (mode == 2) {
        limit = MAX(limit, 125); // L2CAP can fragment a single VBR peak
    }
    limit = MIN(limit, sizeof(pusher_temp_data));
    if (mode && !tx_frame_pending) {
        uint16_t bytes = 0;
        uint16_t consumed = pack_audio_batch(limit, &bytes, mode == 2);
        if (consumed) {
            if (bt_gatt_notify(conn, &audio_service.attrs[1], pusher_temp_data, bytes) != 0) {
                return false;
            }
            packet_next_index++;
            ring_buf_get(&ring_buf, NULL, consumed);
            return true;
        }
        if (mode == 2) {
            return false;
        }
    }
    if (!load_tx_frame()) {
        return false;
    }

    uint8_t *buffer = tx_buffer + RING_BUFFER_HEADER_SIZE;
    const int max_retries = 3;

    while (tx_gatt_offset < tx_buffer_size) {
        uint16_t id = packet_next_index;
        uint32_t packet_size = MIN(limit - NET_BUFFER_HEADER_SIZE, tx_buffer_size - tx_gatt_offset);
        pusher_temp_data[0] = id & 0xFF;
        pusher_temp_data[1] = (id >> 8) & 0xFF;
        pusher_temp_data[2] = tx_gatt_index;
        memcpy(pusher_temp_data + NET_BUFFER_HEADER_SIZE, buffer + tx_gatt_offset, packet_size);

        int retry_count = 0;
        while (retry_count < max_retries) {
            int err =
                bt_gatt_notify(conn, &audio_service.attrs[1], pusher_temp_data, packet_size + NET_BUFFER_HEADER_SIZE);

            if (err) {
                LOG_DBG("bt_gatt_notify failed (err %d)", err);
                LOG_DBG("MTU: %d, packet_size: %d", current_mtu, packet_size + NET_BUFFER_HEADER_SIZE);
                k_sleep(K_MSEC(1));
                retry_count++;
                continue;
            }

            break;
        }

        if (retry_count >= max_retries) {
            LOG_ERR("Failed to send packet after %d retries", max_retries);
            return false;
        }

        packet_next_index++;
        tx_gatt_offset += packet_size;
        tx_gatt_index++;
    }

    consume_tx_frame();
    return true;
}
#define OPUS_PREFIX_LENGTH 1
#define OPUS_PADDED_LENGTH 80
#define MAX_WRITE_SIZE 440
static uint8_t storage_temp_data[MAX_WRITE_SIZE];
static uint32_t offset = 0;
static uint16_t buffer_offset = 0;
// bool write_to_storage(void)
// {
//     if (!load_tx_frame())
//     {
//         return false;
//     }

//     uint8_t *buffer = tx_buffer+2;
//     const uint32_t packet_size = tx_buffer_size;
//     //load into write at 400 bytes at a time. is faster
//     memcpy(storage_temp_data + OPUS_PREFIX_LENGTH + buffer_offset, buffer, packet_size);
//     storage_temp_data[buffer_offset] = (uint8_t)tx_buffer_size;

//     buffer_offset = buffer_offset+OPUS_PADDED_LENGTH;
//     if(buffer_offset >= OPUS_PADDED_LENGTH*5) {
//     uint8_t *write_ptr = (uint8_t*)storage_temp_data;
//     write_to_file(write_ptr,OPUS_PADDED_LENGTH*5);

//     buffer_offset = 0;
//     }

//     return true;
// }
// for improving ble bandwidth
bool write_to_storage(void)
{ // max possible packing
    if (!load_tx_frame()) {
        return false;
    }

    uint8_t *buffer = tx_buffer + RING_BUFFER_HEADER_SIZE;
    uint8_t packet_size = (uint8_t) (tx_buffer_size + OPUS_PREFIX_LENGTH);

    // buffer_offset = buffer_offset+amount_to_fill;
    // check if adding the new packet will cause a overflow
    if (buffer_offset + packet_size > MAX_WRITE_SIZE - 1) {

        storage_temp_data[buffer_offset] = tx_buffer_size;
        uint8_t *write_ptr = storage_temp_data;
        write_to_file(write_ptr, MAX_WRITE_SIZE);

        buffer_offset = packet_size;
        storage_temp_data[0] = tx_buffer_size;
        memcpy(storage_temp_data + 1, buffer, tx_buffer_size);

    } else if (buffer_offset + packet_size == MAX_WRITE_SIZE - 1) { // exact frame needed
        storage_temp_data[buffer_offset] = tx_buffer_size;
        memcpy(storage_temp_data + buffer_offset + 1, buffer, tx_buffer_size);
        buffer_offset = 0;
        uint8_t *write_ptr = (uint8_t *) storage_temp_data;
        write_to_file(write_ptr, MAX_WRITE_SIZE);

    } else {
        storage_temp_data[buffer_offset] = tx_buffer_size;
        memcpy(storage_temp_data + buffer_offset + 1, buffer, tx_buffer_size);
        buffer_offset = buffer_offset + packet_size;
    }

    consume_tx_frame();
    return true;
}

static bool use_storage = true;
#define MAX_FILES 10
#define MAX_AUDIO_FILE_SIZE 300000
static int recent_file_size_updated = 0;
static uint8_t heartbeat_count = 0;
void update_file_size()
{
    file_num_array[0] = get_file_size(1);
    file_num_array[1] = get_offset();
    // LOG_PRINTK("file size for file count %d %d\n",file_count,file_num_array[0]);
    // LOG_PRINTK("offset for file count %d %d\n",file_count,file_num_array[1]);
}

void pusher(void)
{
    k_msleep(500);
    static atomic_val_t handled_connection_generation = 0;

    while (1) {
        k_sem_take(&pusher_wake_sem, K_FOREVER);

        atomic_val_t generation = atomic_get(&connection_generation);
        if (current_connection != NULL && generation != handled_connection_generation) {
            k_msleep(100);
            LOG_PRINTK("updating file size\n");
            update_file_size();
            handled_connection_generation = generation;
        }

        while (tx_frame_pending || !ring_buf_is_empty(&ring_buf)) {
            // Never replay a previous connection's audio to a new subscriber.
            uint8_t head[RING_BUFFER_HEADER_SIZE];
            if (tx_frame_pending) {
                if (sys_get_le16(tx_buffer + 4) != audio_session()) {
                    consume_tx_frame();
                    continue;
                }
            } else if (ring_buf_peek(&ring_buf, head, sizeof(head)) == sizeof(head) &&
                       sys_get_le16(head + 4) != audio_session()) {
                ring_buf_get(&ring_buf, NULL, sizeof(head) + sys_get_le16(head));
                continue;
            }
            struct bt_conn *conn = current_connection;
            if (conn) {
                conn = bt_conn_ref(conn);
            }

            bool valid = true;
            if (current_mtu < MINIMAL_PACKET_SIZE) {
                valid = false;
            } else if (!conn || !teletine_sec_link_secure(conn)) {
                valid = false;
            } else {
                valid = bt_gatt_is_subscribed(conn, &audio_service.attrs[1], BT_GATT_CCC_NOTIFY);
            }

            bool progressed = false;
            if (!valid && !storage_is_on) {
                bool result = false;
                if (file_num_array[1] < MAX_STORAGE_BYTES) {
                    k_mutex_lock(&write_sdcard_mutex, K_FOREVER);
                    if (is_sd_on()) {
                        result = write_to_storage();
                    }
                    k_mutex_unlock(&write_sdcard_mutex);
                }
                if (result) {
                    progressed = true;
                    heartbeat_count++;
                    if (heartbeat_count == 255) {
                        update_file_size();
                        heartbeat_count = 0;
                        LOG_PRINTK("drawing\n");
                    }
                }
            }

            if (valid) {
                progressed = push_to_gatt(conn);
            }

            if (conn) {
                bt_conn_unref(conn);
            }

            if (!progressed) {
                if (valid) {
                    // A full queue cannot produce another wakeup. Retry independently.
                    k_sleep(K_MSEC(5));
                    continue;
                }
                break;
            }

            k_yield();
        }
    }
}
extern struct bt_gatt_service storage_service;
//
// Public functions
//
int bt_off()
{
    // First disconnect any active connections
    if (current_connection != NULL) {
        bt_conn_disconnect(current_connection, BT_HCI_ERR_REMOTE_USER_TERM_CONN);
        bt_conn_unref(current_connection);
        current_connection = NULL;
    }

    // Stop advertising
    int err = bt_le_adv_stop();
    if (err) {
        LOG_ERR("Failed to stop Bluetooth advertising %d", err);
    }

    // Disable Bluetooth
    err = bt_disable();
    if (err) {
        LOG_ERR("Failed to disable Bluetooth %d", err);
    }

    // Turn off other peripherals
    k_mutex_lock(&write_sdcard_mutex, K_FOREVER);
    sd_off();
    k_mutex_unlock(&write_sdcard_mutex);
    mic_off();

    // Ensure all Bluetooth resources are cleaned up
    is_connected = false;
    storage_is_on = false;
    current_mtu = 0;
    k_sem_give(&pusher_wake_sem);

    return 0;
}
int bt_on()
{
    int err = bt_enable(NULL);
    teletine_sec_after_bt_enable();
    teletine_sec_adv_start();
    bt_gatt_service_register(&storage_service);
    sd_on();
    mic_on();
    k_sem_give(&pusher_wake_sem);

    return 0;
}

// periodic advertising
int transport_start()
{
    k_mutex_init(&write_sdcard_mutex);

    // Configure callbacks
    bt_conn_cb_register(&_callback_references);

    // Enable Bluetooth
    int err = bt_enable(NULL);
    if (err) {
        LOG_ERR("Transport bluetooth init failed (err %d)", err);
        return err;
    }
    LOG_INF("Transport bluetooth initialized");

    teletine_sec_after_bt_enable();

    //  Enable button
#ifdef CONFIG_OMI_ENABLE_BUTTON
    register_button_service();
#endif

#ifdef CONFIG_OMI_ENABLE_SPEAKER
    register_speaker_service();
#endif

    // Start advertising
    memset(storage_temp_data, 0, OPUS_PADDED_LENGTH * 4);
    bt_gatt_service_register(&storage_service);
    bt_gatt_service_register(&audio_service);
    bt_gatt_service_register(&dfu_service);
#ifdef CONFIG_OMI_ENABLE_ACCELEROMETER
    bt_gatt_service_register(&accel_service);
#endif
    err = teletine_sec_adv_start();
    if (err) {
        LOG_ERR("Transport advertising failed to start (err %d)", err);
        return err;
    } else {
        LOG_INF("Advertising successfully started");
    }

    int battErr = 0;
    battErr |= battery_init();
    battErr |= battery_charge_start();
    if (battErr) {
        LOG_ERR("Battery init failed (err %d)", battErr);
    } else {
        LOG_INF("Battery initialized");
    }

    // Start pusher
    ring_buf_init(&ring_buf, sizeof(tx_queue), tx_queue);
    k_thread_create(&pusher_thread,
                    pusher_stack,
                    K_THREAD_STACK_SIZEOF(pusher_stack),
                    (k_thread_entry_t) pusher,
                    NULL,
                    NULL,
                    NULL,
                    K_PRIO_PREEMPT(7),
                    0,
                    K_NO_WAIT);

    return 0;
}

struct bt_conn *get_current_connection()
{
    return current_connection;
}

int broadcast_audio_packets(uint8_t *buffer, size_t size, uint16_t frame, uint8_t kbps, uint16_t session)
{
    if (!size || size > CODEC_OUTPUT_MAX_BYTES) {
        return -EINVAL;
    }
    if (!is_connected && !is_sd_on()) {
        return 0;
    }
    const uint32_t bytes = RING_BUFFER_HEADER_SIZE + size;
    atomic_set(&latest_frame, frame);
    if (ring_buf_space_get(&ring_buf) < bytes) {
        k_sem_give(&pusher_wake_sem);
        return -ENOSPC;
    }
    sys_put_le16(size, enqueue_record);
    sys_put_le16(frame, enqueue_record + 2);
    sys_put_le16(session, enqueue_record + 4);
    enqueue_record[6] = kbps;
    memcpy(enqueue_record + RING_BUFFER_HEADER_SIZE, buffer, size);
    ring_buf_put(&ring_buf, enqueue_record, bytes);
    k_sem_give(&pusher_wake_sem);
    return 0;
}

void accel_off(void)
{
    accel_ready = false;
    accel_subscribed = false;
    imu_powered = false;
    if (gpio_is_ready_dt(&accel_gpio_pin)) {
        gpio_pin_configure_dt(&accel_gpio_pin, GPIO_OUTPUT_INACTIVE);
        gpio_pin_set_dt(&accel_gpio_pin, 0);
    }
}
