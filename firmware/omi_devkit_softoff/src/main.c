#include <zephyr/kernel.h>
#include <zephyr/logging/log.h>
#include <zephyr/pm/device.h>

#include "button.h"
#include "codec.h"
#include "config.h"
#include "led.h"
#include "lib/battery/battery.h"
#include "mic.h"
#include "sdcard.h"
#include "speaker.h"
#include "storage.h"
#include "transport.h"
#include "usb.h"
#include "utils.h"
#include "wdog_facade.h"

/* ---- 软件开关机（我们加的，见 06-吊坠固件/README.md 第二步）----
 * 按一下 RST 开机，再按一下关机。关机 = nRF52840 的 System OFF（几 µA）。
 * 开/关状态记在芯片 Flash 里（storage_partition 的最后一页，现在没人用）：
 *   每次切换就在这一页里追加写一个 0 字，写了奇数个 = 开，偶数个 = 关；写满才擦一次。
 * 最早用 GPREGRET2 记状态，实测每次按 RST 都会被清掉（多半是 UF2 bootloader），所以改用 Flash。
 * 不是按 RST 引起的启动（刚接电池、USB 上电、看门狗……）一律开机。 */
#include <zephyr/drivers/flash.h>

#define SOFTOFF_PAGE_ADDR 0xF3000u     /* storage_partition 0xEC000–0xF4000 的最后 4 KB */
#define SOFTOFF_PAGE_SIZE 4096u
#define SOFTOFF_WORDS (SOFTOFF_PAGE_SIZE / 4)
static uint32_t softoff_resetreas; /* main() 一开始抓下来，官方 print_reset_reason() 会清掉它 */

static uint32_t softoff_count(void)
{
    const volatile uint32_t *w = (const volatile uint32_t *)SOFTOFF_PAGE_ADDR;
    uint32_t n = 0;
    while (n < SOFTOFF_WORDS && w[n] != 0xFFFFFFFFu) {
        n++;
    }
    return n;
}

static void softoff_append(void)
{
    const struct device *fl = DEVICE_DT_GET(DT_CHOSEN(zephyr_flash_controller));
    uint32_t n = softoff_count();
    uint32_t zero = 0;
    if (n >= SOFTOFF_WORDS) {
        flash_erase(fl, SOFTOFF_PAGE_ADDR, SOFTOFF_PAGE_SIZE);
        n = 0;
    }
    flash_write(fl, SOFTOFF_PAGE_ADDR + n * 4, &zero, 4);
}

/* 关掉所有引脚的 SENSE（电平唤醒）并清掉锁存，否则 System OFF 会被立刻叫醒 */
static void softoff_disable_wake_pins(void)
{
    for (int i = 0; i < 32; i++) {
        NRF_P0->PIN_CNF[i] &= ~GPIO_PIN_CNF_SENSE_Msk;
    }
    for (int i = 0; i < 16; i++) {
        NRF_P1->PIN_CNF[i] &= ~GPIO_PIN_CNF_SENSE_Msk;
    }
    NRF_P0->LATCH = 0xFFFFFFFF;
    NRF_P1->LATCH = 0xFFFFFFFF;
    NRF_GPIOTE->INTENCLR = 0xFFFFFFFF;
    NRF_POWER->INTENCLR = 0xFFFFFFFF;
    NRF_POWER->EVENTS_USBDETECTED = 0;
    NRF_POWER->EVENTS_USBREMOVED = 0;
    NRF_USBD->INTENCLR = 0xFFFFFFFF;
}

/* 在 led_start() 之后、看门狗和蓝牙启动之前调用 */
static void softoff_check(void)
{
    bool was_on = softoff_count() & 1;
    bool by_rst = softoff_resetreas & POWER_RESETREAS_RESETPIN_Msk;

    if (by_rst && was_on) {
        softoff_append();                  /* 记下"已关机" */
        led_shutdown_animation();          /* 关机回执：纯红渐暗一次（bootloader 自己会先闪红，别再闪两下以免像按了两次） */
        set_led_red(false);
        set_led_green(false);
        set_led_blue(false);               /* System OFF 时引脚保持现状，先把灯写灭 */
#ifdef CONFIG_OMI_ENABLE_ACCELEROMETER
        accel_off();                       /* 关掉板载六轴 IMU 供电，避免 System OFF 漏电 */
#endif
        (void)irq_lock();                  /* 锁住中断，别让驱动再把唤醒打开 */
        softoff_disable_wake_pins();
        __DSB();
        NRF_POWER->SYSTEMOFF = 1;
        while (1) {
        }
    }
    if (!was_on) {
        softoff_append();                  /* 记下"已开机" */
    }
    /* 开机动画统一由紧随其后的 led_boot_animation() 播放（冰蓝单次柔和呼吸） */
}
#define BOOT_BLINK_DURATION_MS 600
#define BOOT_PAUSE_DURATION_MS 200
#define VBUS_DETECT (1U << 20)
#define WAKEUP_DETECT (1U << 16)
LOG_MODULE_REGISTER(main, CONFIG_LOG_DEFAULT_LEVEL);

static void codec_handler(uint8_t *data, size_t len, uint16_t frame, uint8_t kbps, uint16_t session)
{
    int err = broadcast_audio_packets(data, len, frame, kbps, session);
    if (err) {
        LOG_ERR("Failed to broadcast audio packets: %d", err);
    }
}

static void mic_handler(int16_t *buffer)
{
    int err = codec_receive_pcm(buffer, MIC_BUFFER_SAMPLES);
    if (err) {
        LOG_ERR("Failed to process PCM data: %d", err);
    }
}

void bt_ctlr_assert_handle(char *name, int type)
{
    LOG_INF("Bluetooth assert: %s (type %d)", name ? name : "NULL", type);
}

static void print_reset_reason(void)
{
    uint32_t reas = NRF_POWER->RESETREAS;

    // Clear the reset reason register
    NRF_POWER->RESETREAS = reas;

    if (reas & POWER_RESETREAS_DOG_Msk) {
        printk("Reset by WATCHDOG\n");
    } else if (reas & POWER_RESETREAS_NFC_Msk) {
        printk("Wake up by NFC field detect\n");
    } else if (reas & POWER_RESETREAS_RESETPIN_Msk) {
        printk("Reset by pin-reset\n");
    } else if (reas & POWER_RESETREAS_SREQ_Msk) {
        printk("Reset by soft-reset\n");
    } else if (reas & POWER_RESETREAS_LOCKUP_Msk) {
        printk("Reset by CPU LOCKUP\n");
    } else if (reas) {
        printk("Reset by a different source (0x%08X)\n", reas);
    } else {
        printk("Power-on-reset\n");
    }
}

bool is_connected = false;
bool is_charging = false;
bool led_offline_buffering = false; /* 预留：后续 2 MB 闪存离线存录音时置 true -> 黄灯双闪 */
bool led_runtime_error = false;     /* 预留：后续闪存写满/运行异常时置 true -> 红灯三连快闪 */
extern bool is_off;
extern bool usb_charge;

static uint8_t cached_batt_pct = 100;

static void refresh_battery_pct(void)
{
#ifdef CONFIG_OMI_ENABLE_BATTERY
    uint16_t mv = 0;
    uint8_t pct = 100;
    if (battery_get_millivolt(&mv) == 0 && battery_get_percentage(&pct, mv) == 0) {
        cached_batt_pct = pct;
    }
#endif
}

static void led_pulse_rgb(bool r, bool g, bool b, int on_ms)
{
    set_led_red(r);
    set_led_green(g);
    set_led_blue(b);
    k_msleep(on_ms);
    set_led_red(false);
    set_led_green(false);
    set_led_blue(false);
}

static void led_error_triple_flash(void)
{
    for (int i = 0; i < 3; i++) {
        led_pulse_rgb(true, false, false, 80);
        if (i < 2) {
            k_msleep(80);
        }
    }
}

/* 致命初始化故障（如麦克风 / 蓝牙 / 编码器启动失败）：持续红灯三连快闪，明确告知用户异常 */
static void led_fatal_error_loop(void)
{
    led_pwm_stop();
    while (1) {
        watchdog_feed();
        led_error_triple_flash();
        k_msleep(1200);
    }
}

/* 最终双灯状态机（小绿灯全程归还给 BQ25101 硬件直控；本函数只控制大 RGB，且只用纯红/纯绿/纯蓝）：
 *   1. 插线 · 充电中       : 纯绿慢呼吸（2.4 s）
 *   2. 插线 · 已充满       : 纯绿常亮
 *   3. 运行异常（闪存满等） : 纯红三连快闪（每 1.8 s）
 *   4. 纯电池 · 电量 <=15% : 红色呼吸，稍亮（每 3 s）
 *   5/6. 纯电池 · 没连手机 : 绿色暗暗慢呼吸（每 5 s）——正常状态，不烦人
 *   7. 纯电池 · 已连手机   : 蓝色暗暗慢呼吸（0.9 s 亮 + 1.4 s 暗，每 6 s） */
/* 灯状态机每秒读一次 BQ25101 /CHG；蓝牙电量服务直接用这个结果，不再自己去碰 P0.17 */
volatile bool teletine_charging = false;

static int led_step(void)
{
    static int64_t next_beat_ms = 0;
    static int64_t next_batt_ms = 0;
    static int64_t next_chg_poll_ms = 0;
    static bool cached_chg = true;
    static uint8_t breath_phase = 0; /* 0..59 -> 60 * 40 ms = 2.4 s */
    static bool was_vbus = false;

    int64_t now = k_uptime_get();

    if (battery_vbus_present()) {
        if (!was_vbus || now >= next_chg_poll_ms) {
            cached_chg = battery_is_charging();
            teletine_charging = cached_chg;
            next_chg_poll_ms = now + 1000;
            if (!was_vbus) {
                breath_phase = 0;
            }
            was_vbus = true;
        }

        if (cached_chg) {
            /* 充电中：纯绿慢呼吸，0..29 渐亮，30..59 渐暗；保留一点底亮，插着 USB 时 PWM 不关 */
            uint32_t half = (breath_phase < 30u) ? breath_phase : (59u - breath_phase);
            uint32_t t = (half * 255u) / 29u;
            uint32_t lvl = 10u + (((t * t) >> 8) * 230u) / 255u; /* 保留极微弱底亮更丝滑 */
            led_pwm_set(0, (uint8_t)lvl, 0); /* 充电中：纯绿慢呼吸（这颗灯混色会散开，只用单色） */
            breath_phase = (uint8_t)((breath_phase + 1u) % 60u);
            return 40;
        } else {
            led_pwm_stop();
            set_led_green(true); /* 充满：绿灯常亮 */
            return 500;
        }
    }

    if (was_vbus) {
        led_pwm_stop();
        was_vbus = false;
        teletine_charging = false;
        next_beat_ms = now;
        next_batt_ms = now;
    }

    if (now >= next_batt_ms) {
        refresh_battery_pct();
        next_batt_ms = now + 30000;
    }

    /* 出错：保留红色三连快闪（要醒目，而且很少出现） */
    if (led_runtime_error) {
        if (now >= next_beat_ms) {
            led_pwm_stop();
            led_error_triple_flash();
            next_beat_ms = k_uptime_get() + 1800;
        }
        int64_t rem = next_beat_ms - k_uptime_get();
        return rem <= 0 ? 20 : (rem > 250 ? 250 : (int)rem);
    }

    /* 其余状态全部是「呼吸」：渐亮 rise ms -> 渐暗 fall ms -> 熄灭到 period ms 再来。
     * 亮度按平方曲线走（人眼感觉更均匀），峰值都不到满亮，不刺眼。 */
    struct breath { uint8_t id, r, g, b, peak; uint16_t rise, fall, period; };
    /* 平时都暗：峰值 1/4 左右。绿色在人眼里比蓝色亮，峰值再低一点。
     * 连上 / 没连上靠颜色区分，节奏都慢，没连上不烦人（允许离线使用，以后还会存进 2 MB 闪存）。 */
    static const struct breath LOW_BATT = {1, 1, 0, 0, 110, 600, 900, 3000};   /* 电量低：红，要提醒，稍亮 */
    static const struct breath BUFFERING = {2, 0, 1, 0, 45, 900, 1400, 5000};  /* 没连上（在存闪存）：绿 */
    static const struct breath SEARCHING = {3, 0, 1, 0, 45, 900, 1400, 5000};  /* 没连上：绿，慢 */
    static const struct breath CONNECTED = {4, 0, 0, 1, 70, 900, 1400, 6000};  /* 已连上：蓝，慢，暗 */
    const struct breath *p = (cached_batt_pct <= 15u)                  ? &LOW_BATT
                             : (!is_connected && led_offline_buffering) ? &BUFFERING
                             : (!is_connected)                          ? &SEARCHING
                                                                        : &CONNECTED;
    static uint8_t cur_id = 0;
    static int64_t cycle_start = 0;
    if (p->id != cur_id || now - cycle_start >= p->period) {
        cur_id = p->id;           /* 状态一变就从头开始一轮 */
        cycle_start = now;
    }
    int64_t t = now - cycle_start;
    uint32_t f; /* 0..255 */
    if (t < p->rise) {
        f = (uint32_t)(t * 255 / p->rise);
    } else if (t < p->rise + p->fall) {
        f = 255u - (uint32_t)((t - p->rise) * 255 / p->fall);
    } else {
        led_pwm_stop();           /* 休息段：关掉 PWM，几乎不耗电 */
        int64_t rem = p->period - t;
        return rem <= 0 ? 20 : (rem > 250 ? 250 : (int)rem);
    }
    uint8_t lvl = (uint8_t)(((f * f) >> 8) * p->peak / 255u);
    if (lvl == 0) {
        led_pwm_stop();
    } else {
        led_pwm_set(p->r ? lvl : 0, p->g ? lvl : 0, p->b ? lvl : 0);
    }
    return 25;
}

void set_led_state()
{
    // Recording and connected state - BLUE

    if (usb_charge) {
        is_charging = !is_charging;
        if (is_charging) {
            set_led_green(true);
        } else {
            set_led_green(false);
        }
    } else {
        set_led_green(false);
    }
    if (is_off) {
        set_led_red(false);
        set_led_blue(false);
        return;
    }
    if (is_connected) {
        set_led_blue(true);
        set_led_red(false);
        return;
    }

    // Recording but lost connection - RED
    if (!is_connected) {
        set_led_red(true);
        set_led_blue(false);
        return;
    }
}

int main(void)
{
    int err;

    softoff_resetreas = NRF_POWER->RESETREAS;
    // Print and clear reset reason
    print_reset_reason();

#if IS_ENABLED(CONFIG_BOARD_ENABLE_DCDC)
    NRF_POWER->DCDCEN = 1;
#else
    NRF_POWER->DCDCEN = 0;
#endif
#if IS_ENABLED(CONFIG_BOARD_ENABLE_DCDC_HV)
    NRF_POWER->DCDCEN0 = 1;
#else
    NRF_POWER->DCDCEN0 = 0;
#endif

    LOG_INF("Booting...\n");

    LOG_INF("Model: %s", CONFIG_BT_DIS_MODEL);
    LOG_INF("Firmware revision: %s", CONFIG_BT_DIS_FW_REV_STR);
    LOG_INF("Hardware revision: %s", CONFIG_BT_DIS_HW_REV_STR);
    // Force QSPI flash into deep sleep mode
    const struct device *flash_dev = DEVICE_DT_GET(DT_NODELABEL(p25q16h));
    if (device_is_ready(flash_dev)) {
        err = pm_device_action_run(flash_dev, PM_DEVICE_ACTION_SUSPEND);
        if (err) {
            LOG_ERR("Failed to suspend QSPI flash: %d", err);
        }
    } else {
        LOG_ERR("QSPI flash device not ready");
    }
    LOG_PRINTK("\n");
    LOG_INF("Initializing LEDs...\n");

    err = led_start();
    if (err) {
        LOG_ERR("Failed to initialize LEDs (err %d)", err);
        return err;
    }

    softoff_check();

    // Sleek single ice-blue breathing swell (~0.9 s) before BLE/mic start
    led_boot_animation();

    // Initialize watchdog early to catch any freezes during boot
    err = watchdog_init();
    if (err) {
        LOG_WRN("Watchdog init failed (err %d), continuing without watchdog", err);
    }

    // Enable battery
#ifdef CONFIG_OMI_ENABLE_BATTERY
    err = battery_init();
    if (err) {
        LOG_ERR("Battery init failed (err %d)", err);
        return err;
    }

    err = battery_charge_start();
    if (err) {
        LOG_ERR("Battery failed to start (err %d)", err);
        return err;
    }
    refresh_battery_pct();
    LOG_INF("Battery initialized");
#endif

    // Enable button
#ifdef CONFIG_OMI_ENABLE_BUTTON
    err = button_init();
    if (err) {
        LOG_ERR("Failed to initialize Button (err %d)", err);
        return err;
    }
    LOG_INF("Button initialized");
    activate_button_work();
#endif

    // Enable accelerometer (6-axis IMU for fidget-slider fusion detection)
#ifdef CONFIG_OMI_ENABLE_ACCELEROMETER
    err = accel_start();
    if (err) {
        LOG_WRN("Accelerometer init failed (err %d), continuing without IMU", err);
    } else {
        LOG_INF("Accelerometer initialized (100 Hz batched BLE)");
    }
#endif

    // Enable speaker
#ifdef CONFIG_OMI_ENABLE_SPEAKER
    err = speaker_init();
    if (err) {
        LOG_ERR("Speaker failed to start");
        return err;
    }
    LOG_INF("Speaker initialized");
#endif

    // Enable sdcard
#ifdef CONFIG_OMI_ENABLE_OFFLINE_STORAGE
    LOG_PRINTK("\n");
    LOG_INF("Mount SD card...\n");

    err = mount_sd_card();
    if (err) {
        LOG_ERR("Failed to mount SD card (err %d)", err);
        return err;
    }
    k_msleep(500);

    LOG_PRINTK("\n");
    LOG_INF("Initializing storage...\n");

    err = storage_init();
    if (err) {
        LOG_ERR("Failed to initialize storage (err %d)", err);
    }
#endif

    // Enable haptic
#ifdef CONFIG_OMI_ENABLE_HAPTIC
    LOG_PRINTK("\n");
    LOG_INF("Initializing haptic...\n");

    err = init_haptic_pin();
    if (err) {
        LOG_ERR("Failed to initialize haptic pin (err %d)", err);
        return err;
    }
    LOG_INF("Haptic pin initialized");
#endif

    // Enable usb
#ifdef CONFIG_OMI_ENABLE_USB
    LOG_PRINTK("\n");
    LOG_INF("Initializing power supply check...\n");

    err = init_usb();
    if (err) {
        LOG_ERR("Failed to initialize power supply (err %d)", err);
        return err;
    }
#endif

    // Start transport
    LOG_PRINTK("\n");
    LOG_INF("Initializing transport...\n");

    int transportErr = transport_start();
    if (transportErr) {
#if defined(CONFIG_SOC_NRF5340_CPUAPP)
        LOG_ERR("Failed to start transport on App Core (err %d)", transportErr);
#elif defined(CONFIG_SOC_NRF5340_CPUNET)
        LOG_ERR("Failed to start transport on Net Core (err %d)", transportErr);
#else
        LOG_ERR("Failed to start transport (err %d)", transportErr);
#endif
        led_fatal_error_loop();
    }

#ifdef CONFIG_OMI_ENABLE_SPEAKER
    play_boot_sound();
#endif

    LOG_PRINTK("\n");
    LOG_INF("Initializing codec...\n");

    // Audio codec(opus) callback
    set_codec_callback(codec_handler);
    err = codec_start();
    if (err) {
        LOG_ERR("Failed to start codec: %d", err);
        led_fatal_error_loop();
    }

#ifdef CONFIG_OMI_ENABLE_HAPTIC
    play_haptic_milli(500);
#endif

    // Indicate microphone initialization
    LOG_PRINTK("\n");
    LOG_INF("Initializing microphone...\n");

    set_mic_callback(mic_handler);
    err = mic_start();
    if (err) {
        LOG_ERR("Failed to start microphone: %d", err);
        led_fatal_error_loop();
    }

    // Indicate successful initialization
    LOG_PRINTK("\n");
    LOG_INF("Device initialized successfully\n");

    // Main loop
    LOG_PRINTK("\n");
    LOG_INF("Entering main loop...\n");

    while (1) {
        watchdog_feed();
        int sleep_ms = led_step();
        k_msleep(sleep_ms);
    }

    // Unreachable
    return 0;
}
