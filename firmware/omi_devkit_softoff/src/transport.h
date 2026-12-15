#ifndef TRANSPORT_H
#define TRANSPORT_H

#include <zephyr/drivers/sensor.h>
typedef struct sensors {

    struct sensor_value a_x;
    struct sensor_value a_y;
    struct sensor_value a_z;
    struct sensor_value g_x;
    struct sensor_value g_y;
    struct sensor_value g_z;
};
/**
 * @brief Initialize the BLE transport logic
 *
 * Initializes the BLE Logic
 *
 * @return 0 if successful, negative errno code if error
 */
int transport_start();
void audio_set_ptt(bool pressed);
bool audio_ptt(void);
uint16_t audio_session(void);
uint8_t audio_target_kbps(void);
int broadcast_audio_packets(uint8_t *buffer, size_t size, uint16_t frame, uint8_t kbps, uint16_t session);
struct bt_conn *get_current_connection();
int bt_on();
int bt_off();

int accel_start(void);
void accel_off(void);
#endif