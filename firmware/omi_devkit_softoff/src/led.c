#include "led.h"

#include <nrfx.h>
#include <zephyr/drivers/gpio.h>
#include <zephyr/logging/log.h>

#include "utils.h"

LOG_MODULE_REGISTER(led, CONFIG_LOG_DEFAULT_LEVEL);

/* 16 MHz / 500 = 32 kHz carrier (far above 8 kHz audio Nyquist, zero audible whine) */
#define LED_PWM_TOP 500U

static uint16_t pwm_seq[4];
static bool pwm_active = false;

int led_start()
{
    ASSERT_TRUE(gpio_is_ready_dt(&led_red));
    ASSERT_OK(gpio_pin_configure_dt(&led_red, GPIO_OUTPUT_INACTIVE));
    ASSERT_TRUE(gpio_is_ready_dt(&led_green));
    ASSERT_OK(gpio_pin_configure_dt(&led_green, GPIO_OUTPUT_INACTIVE));
    ASSERT_TRUE(gpio_is_ready_dt(&led_blue));
    ASSERT_OK(gpio_pin_configure_dt(&led_blue, GPIO_OUTPUT_INACTIVE));
    LOG_INF("LEDs started");
    return 0;
}

void set_led_red(bool on)
{
    gpio_pin_set_dt(&led_red, on);
}

void set_led_green(bool on)
{
    gpio_pin_set_dt(&led_green, on);
}

void set_led_blue(bool on)
{
    gpio_pin_set_dt(&led_blue, on);
}

void led_pwm_stop(void)
{
    if (pwm_active) {
        NRF_PWM0->EVENTS_STOPPED = 0;
        NRF_PWM0->TASKS_STOP = 1;
        for (int i = 0; i < 100 && !NRF_PWM0->EVENTS_STOPPED; i++) {
            k_busy_wait(5);
        }
        NRF_PWM0->ENABLE = 0;
        pwm_active = false;
    }
    set_led_red(false);
    set_led_green(false);
    set_led_blue(false);
}

void led_pwm_set(uint8_t r, uint8_t g, uint8_t b)
{
    if (r == 0 && g == 0 && b == 0) {
        led_pwm_stop();
        return;
    }

    /* 实测（2026-12-12）：原来按「compare = TOP 为灭」写，结果亮暗整个反了
     * （要冰蓝却出现红/白/黄）。在这块板上 compare = 0 才是灭、compare = TOP 是全亮，
     * 所以直接按亮度比例给 compare。 */
    pwm_seq[0] = (uint16_t)(((uint32_t)r * LED_PWM_TOP + 127U) / 255U);
    pwm_seq[1] = (uint16_t)(((uint32_t)g * LED_PWM_TOP + 127U) / 255U);
    pwm_seq[2] = (uint16_t)(((uint32_t)b * LED_PWM_TOP + 127U) / 255U);
    pwm_seq[3] = (uint16_t)LED_PWM_TOP;

    if (!pwm_active) {
        NRF_PWM0->ENABLE = 0;
        NRF_PWM0->PSEL.OUT[0] = led_red.pin;
        NRF_PWM0->PSEL.OUT[1] = led_green.pin;
        NRF_PWM0->PSEL.OUT[2] = led_blue.pin;
        NRF_PWM0->PSEL.OUT[3] = 0xFFFFFFFFU;
        NRF_PWM0->MODE = PWM_MODE_UPDOWN_Up;
        NRF_PWM0->PRESCALER = PWM_PRESCALER_PRESCALER_DIV_1;
        NRF_PWM0->COUNTERTOP = LED_PWM_TOP;
        NRF_PWM0->LOOP = 0;
        NRF_PWM0->DECODER = (PWM_DECODER_LOAD_Individual << PWM_DECODER_LOAD_Pos) |
                            (PWM_DECODER_MODE_RefreshCount << PWM_DECODER_MODE_Pos);
        NRF_PWM0->SEQ[0].PTR = (uint32_t)pwm_seq;
        NRF_PWM0->SEQ[0].CNT = 4;
        NRF_PWM0->SEQ[0].REFRESH = 0;
        NRF_PWM0->SEQ[0].ENDDELAY = 0;
        NRF_PWM0->SHORTS = 0;
        NRF_PWM0->ENABLE = 1;
        pwm_active = true;
    }

    NRF_PWM0->EVENTS_SEQEND[0] = 0;
    NRF_PWM0->TASKS_SEQSTART[0] = 1;
}

/* 这颗 RGB 灯三个发光点分开、没有扩散罩，混色（黄/橙/冰蓝）近看会散成红绿蓝，
 * 所以所有灯语只用纯红 / 纯绿 / 纯蓝。 */
void led_boot_animation(void)
{
    /* 开机：纯蓝单次柔和呼吸（~0.9 s）：400 ms 渐亮 -> 100 ms 停 -> 400 ms 渐灭 */
    const int steps = 25;
    for (int i = 1; i <= steps; i++) {
        uint32_t t = ((uint32_t)i * 255U) / (uint32_t)steps;
        uint32_t lvl = (t * t) >> 8; /* gamma-like perception curve */
        led_pwm_set(0, 0, (uint8_t)lvl);
        k_msleep(16);
    }
    k_msleep(100);
    for (int i = steps - 1; i >= 0; i--) {
        uint32_t t = ((uint32_t)i * 255U) / (uint32_t)steps;
        uint32_t lvl = (t * t) >> 8;
        led_pwm_set(0, 0, (uint8_t)lvl);
        k_msleep(16);
    }
    led_pwm_stop();
}

void led_shutdown_animation(void)
{
    /* 关机：纯红从亮到灭慢慢暗下去一次（~0.8 s）。
     * 不用「闪两下」：每次按 RST，UF2 bootloader 自己会先闪红，两组闪烁会被当成按了两次。 */
    led_pwm_set(255, 0, 0);
    k_msleep(150);
    const int steps = 40;
    for (int i = steps - 1; i >= 0; i--) {
        uint32_t t = ((uint32_t)i * 255U) / (uint32_t)steps;
        led_pwm_set((uint8_t)((t * t) >> 8), 0, 0);
        k_msleep(16);
    }
    led_pwm_stop();
}
