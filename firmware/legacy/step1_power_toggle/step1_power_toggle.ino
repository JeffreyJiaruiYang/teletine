// 第一步：用复位键开关机。开机后什么也不做，只亮绿灯。
//
// 板子：Seeed XIAO nRF52840 (Sense)
// Arduino 板卡包：Seeed nRF52 Boards（不是 mbed 版）
//
// 原理
// - nRF52840 有一个"System OFF"模式：几乎全部断电，只剩几 µA。
//   在这个模式下按 RST，芯片会醒来，从头启动。
// - 芯片里有一个小寄存器 GPREGRET2：按 RST 复位、从 System OFF 醒来都不会清零，
//   只有断电再上电（比如插上电池）才会变回 0。
// - 所以每次启动看一眼它，就知道"上一次是开着还是关着"：
//     上次开着 → 这次关机    上次关着（或刚上电）→ 这次开机
//   效果就是：按一下 RST 开，再按一下关。
//
// 注意：不要用 GPREGRET（第一个），bootloader 用它存刷机标记。

#define FLAG_ON 0xA5          // 随便选的数，表示"现在是开机状态"

// XIAO 板载 RGB 灯是"低电平亮"：写 LOW 亮，写 HIGH 灭
void ledsOff() {
  digitalWrite(LED_RED, HIGH);
  digitalWrite(LED_GREEN, HIGH);
  digitalWrite(LED_BLUE, HIGH);
}

void blink(int pin, int times) {
  for (int i = 0; i < times; i++) {
    digitalWrite(pin, LOW);  delay(150);
    digitalWrite(pin, HIGH); delay(150);
  }
}

void powerOff() {
  NRF_POWER->GPREGRET2 = 0;   // 记下"已关机"
  blink(LED_RED, 2);          // 关机回执：红灯闪两下
  ledsOff();                  // System OFF 时引脚会保持现在的电平，所以先把灯写成灭
  delay(10);
  NRF_POWER->SYSTEMOFF = 1;   // 进入 System OFF，下面的代码不会再执行
  while (true) {}
}

void setup() {
  pinMode(LED_RED, OUTPUT);
  pinMode(LED_GREEN, OUTPUT);
  pinMode(LED_BLUE, OUTPUT);
  ledsOff();

  if (NRF_POWER->GPREGRET2 == FLAG_ON) {
    powerOff();               // 上次是开着的 → 这次按 RST 的意思是关机
  }

  NRF_POWER->GPREGRET2 = FLAG_ON;   // 记下"已开机"
  blink(LED_GREEN, 2);              // 开机回执：绿灯闪两下
  digitalWrite(LED_GREEN, LOW);     // 然后常亮
}

void loop() {
  delay(1000);                // 第一步什么也不做
}
