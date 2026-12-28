// The ring carrier's XIAO sketch on the host: the 35-pixel comet, breathe,
// gain arc and dimming, driven through the ring link exactly as the
// console sends it, and the encoder/button counters it reports back.
#include <cassert>
#include <cstdio>

#include "../ring_board/ring_board.ino"

static void at(uint32_t now) {
  fake_arduino::now = now;
  loop();
}

static void send(ring_link::RingState state, uint32_t now, bool corrupt = false) {
  uint8_t payload[ring_link::STATE_LEN], packet[ring_link::MAX_FRAME];
  ring_link::encodeState(state, payload);
  const size_t size = ring_link::encode(ring_link::STATE, payload, packet);
  if (corrupt) packet[size - 2] ^= 1;
  for (size_t i = 0; i < size; ++i) ringLink.received.push_back(packet[i]);
  at(now);
}

static void sendLevel(uint8_t level, uint32_t now) {
  const uint8_t payload[ring_link::LEVEL_LEN] = {level};
  uint8_t packet[ring_link::MAX_FRAME];
  const size_t size = ring_link::encode(ring_link::LEVEL, payload, packet);
  for (size_t i = 0; i < size; ++i) ringLink.received.push_back(packet[i]);
  at(now);
}

// The console resends the state every 100 ms; hold it there while time passes.
static void hold(ring_link::RingState state, uint32_t &now, uint32_t duration) {
  for (uint32_t step = 0; step < duration; step += 50) send(state, now += 50);
}

static ring_link::RingState live(Rgb c = {0, 0, 0}, uint8_t gain = 0, uint8_t flags = 0) {
  ring_link::RingState s;
  s.r = c.r; s.g = c.g; s.b = c.b; s.gain = gain;
  s.flags = ring_link::FLAG_LIVE | flags;
  return s;
}

// One channel of a single-channel pixel at `level` of 255, as scalePixel
// renders it.
static uint32_t onePixel(uint8_t value, uint8_t level) {
  uint8_t r = value, g = 0, b = 0;
  ring_link::scalePixel(r, g, b, level);
  return r;
}

static uint32_t shown(unsigned i) { return ring.getPixelColor(i); }

static uint32_t channelTotal() {
  uint32_t total = 0;
  for (unsigned i = 0; i < RING_N; ++i) {
    const uint32_t p = shown(i);
    total += (p >> 16) + ((p >> 8) & 255) + (p & 255);
  }
  return total;
}

static void expectDark() {
  for (unsigned i = 0; i < RING_N; ++i) assert(shown(i) == 0);
}

// What the ring's patterns peak at. Every assertion holds whatever it is.
static const uint32_t CEILING = RING_CEILING;

// The approved 40-pixel profile on 35 pixels: the two-pixel lead at 192, never
// brightening toward the tail, the first ~40 % at half the peak or more, and
// the last quarter of the ring dark.
static void cometProfile() {
  assert(RING_N == 35);
  assert(g_cometDuty[0] == 192 && g_cometDuty[1] == 192);
  for (unsigned i = 1; i < RING_N; ++i) assert(g_cometDuty[i] <= g_cometDuty[i - 1]);
  for (unsigned i = 0; i <= 14; ++i) assert(g_cometDuty[i] >= 96);
  for (unsigned i = 27; i < RING_N; ++i) assert(g_cometDuty[i] == 0);
  assert(g_cometDuty[26] > 0 && g_cometDuty[26] <= 2);  // the tail eases out
}

// Inspect transmitted duty: a second gamma pass would shorten the tail.
static void cometOutput() {
  g_ringPhase = 0;
  paintComet({0, 255, 0});
  showRing();
  assert(shown(0) == (CEILING << 8) && shown(RING_N - 1) == (CEILING << 8));
  for (unsigned behind = 0; behind < RING_N; ++behind) {
    const uint32_t p = shown((RING_N - behind) % RING_N);
    assert((p & 0xff00ff) == 0 && ((p >> 8) & 255) == (g_cometDuty[behind] * CEILING + 96) / 192);
  }
  // A fractional phase blends neighbouring frames, including across the seam.
  g_ringPhase = RING_N - 0.5f;
  paintComet({0, 255, 0});
  showRing();
  assert(((shown(0) >> 8) & 255) == (CEILING + 0U + 1) / 2);
  // The weaker yellow channel survives to the tail with one gamma pass.
  g_ringPhase = 0;
  paintComet(Rgb{255, 235, 0});
  showRing();
  const unsigned yellowGreen = Adafruit_NeoPixel::gamma8(235);
  for (unsigned behind = 0; behind < 26; ++behind) {
    const uint32_t p = shown((RING_N - behind) % RING_N);
    const unsigned red = p >> 16, green = (p >> 8) & 255;
    assert(red > 0 && green == (red * yellowGreen + 127) / 255 && (p & 255) == 0);
  }
  // No total limit (SEG-115): a white comet goes out as painted at every
  // quarter-pixel phase.
  for (unsigned quarter = 0; quarter < RING_N * 4; ++quarter) {
    g_ringPhase = quarter / 4.0f;
    paintComet({255, 255, 255});
    uint32_t requested[RING_N];
    for (unsigned i = 0; i < RING_N; ++i) requested[i] = g_pixels[i];
    showRing();
    for (unsigned i = 0; i < RING_N; ++i) assert(shown(i) == requested[i]);
  }
  // So does a full-white ring, the trunk's design load: nothing scales it.
  for (unsigned i = 0; i < RING_N; ++i) g_pixels[i] = 0xffffff;
  showRing();
  for (unsigned i = 0; i < RING_N; ++i) assert(shown(i) == 0xffffff);
  assert(channelTotal() == RING_N * 3u * 255u);
}

static void lifecycle() {
  uint32_t now = 100000;
  at(now);
  expectDark();  // nothing from the console yet

  // Standby breathes green up to the ceiling and never goes black.
  send(live(), now += 20);
  unsigned lowest = 255, highest = 0;
  now = 120000;  // an exact breathe-cycle boundary
  for (unsigned tick = 0; tick <= 60; ++tick) {
    send(live(), now += 20);
    assert(g_ringView == RING_BREATHE);
    const unsigned green = (shown(0) >> 8) & 255;
    assert(green > 0);
    if (green < lowest) lowest = green;
    if (green > highest) highest = green;
    for (unsigned i = 0; i < RING_N; ++i) assert(shown(i) == (green << 8));
  }
  assert(highest == CEILING && lowest * 4 < highest);

  // Activity: one revolution every 1100 ms.
  const Rgb amber = {255, 235, 0};
  const auto playingState = live(amber, 0, ring_link::FLAG_ACTIVE | ring_link::FLAG_LOADED);
  send(playingState, now += 20);
  g_ringPhase = 0;
  g_ringLastMs = now;
  hold(playingState, now, 550);
  assert(g_ringView == RING_COMET && std::fabs(g_ringPhase - RING_N / 2.0f) < 0.01f);
  hold(playingState, now, 550);
  assert(std::fabs(g_ringPhase) < 0.01f || std::fabs(g_ringPhase - RING_N) < 0.01f);
  send(playingState, now += 20);
  uint32_t playing[RING_N];
  for (unsigned i = 0; i < RING_N; ++i) playing[i] = shown(i);
  const float phase = g_ringPhase;

  // A Stop with a loop loaded freezes the comet, in the colour it played in.
  send(live({0, 0, 0}, 0, ring_link::FLAG_LOADED), now += 20);
  hold(live({0, 0, 0}, 0, ring_link::FLAG_LOADED), now, 200);
  assert(g_ringPhase == phase);
  for (unsigned i = 0; i < RING_N; ++i) assert(shown(i) == playing[i]);

  // A level change shows the arc for 900 ms, then the frozen comet returns.
  send(live({0, 0, 0}, 255, ring_link::FLAG_LOADED), now += 20);
  assert(g_ringView == RING_ARC);
  for (unsigned i = 0; i < RING_N; ++i) assert(shown(i) == (CEILING << 8));
  hold(live({0, 0, 0}, 255, ring_link::FLAG_LOADED), now, 850);
  assert(g_ringView == RING_ARC);
  hold(live({0, 0, 0}, 255, ring_link::FLAG_LOADED), now, 100);
  assert(g_ringView == RING_COMET && g_ringPhase == phase);
  send(live({0, 0, 0}, 128, ring_link::FLAG_LOADED), now += 20);
  const unsigned lit = (128 * RING_N + 254) / 255;
  for (unsigned i = 0; i < RING_N; ++i) assert(shown(i) == (i < lit ? (CEILING << 8) : 0));

  // Idle: the still arc drops to ~20 % on the next render, and comes back.
  const auto dimmedArc = live({0, 0, 0}, 128, ring_link::FLAG_LOADED | ring_link::FLAG_DIMMED);
  send(dimmedArc, now += 20);
  const uint32_t dimGreen = onePixel(CEILING, ring_link::DIM_LEVEL);
  assert(dimGreen == (CEILING * ring_link::DIM_LEVEL + 127) / 255);
  for (unsigned i = 0; i < RING_N; ++i) assert(shown(i) == (i < lit ? (dimGreen << 8) : 0));
  send(live({0, 0, 0}, 128, ring_link::FLAG_LOADED), now += 20);
  for (unsigned i = 0; i < RING_N; ++i) assert(shown(i) == (i < lit ? (CEILING << 8) : 0));
  // A lit channel never dims to black.
  // A lit pixel never dims to black, and keeps its hue: a weak component
  // drops out rather than rising to match the strong one.
  {
    uint8_t r = 0, g = 0, b = 0;
    ring_link::scalePixel(r, g, b, ring_link::DIM_LEVEL);
    assert(!r && !g && !b);
    r = 0; g = 2; b = 0;
    ring_link::scalePixel(r, g, b, ring_link::DIM_LEVEL);
    assert(!r && g == 1 && !b);
    r = 191; g = 2; b = 0;
    ring_link::scalePixel(r, g, b, ring_link::DIM_LEVEL);
    assert(r == 38 && !g && !b);
    r = 191; g = 40; b = 0;
    ring_link::scalePixel(r, g, b, 8);
    assert(r == 6 && g == 1 && !b);
    assert(ring_link::outputLevel(1, true) == 1 && ring_link::outputLevel(255, false) == 255);
  }

  // The console's LED level (#1564) scales the still arc at once, under the
  // idle dim, and a level of 0 is ignored.
  sendLevel(128, now += 1);
  at(now += 20);
  const uint32_t halfGreen = onePixel(CEILING, 128);
  for (unsigned i = 0; i < RING_N; ++i) assert(shown(i) == (i < lit ? (halfGreen << 8) : 0));
  send(dimmedArc, now += 20);
  for (unsigned i = 0; i < RING_N; ++i)
    assert(shown(i) == (i < lit ? (onePixel(CEILING, ring_link::outputLevel(128, true)) << 8) : 0));
  send(live({0, 0, 0}, 128, ring_link::FLAG_LOADED), now += 20);
  sendLevel(0, now += 1);
  at(now += 20);
  for (unsigned i = 0; i < RING_N; ++i) assert(shown(i) == (i < lit ? (halfGreen << 8) : 0));
  sendLevel(255, now += 1);
  at(now += 20);
  for (unsigned i = 0; i < RING_N; ++i) assert(shown(i) == (i < lit ? (CEILING << 8) : 0));
  assert(g_parser.dropped == 0);

  // Not live, a corrupt frame, or silence for 500 ms: dark.
  ring_link::RingState goodbye;
  send(goodbye, now += 1000);
  expectDark();
  send(live(), now += 20);
  assert(channelTotal() > 0);
  send(live(), now += 20, true);  // dropped; the last good one still holds
  assert(channelTotal() > 0 && g_parser.dropped == 1);
  at(now += 600);
  expectDark();
  // A stale console takes the level back to full; a LEVEL just before the
  // next state sets it, so the ring comes back at that level.
  assert(g_level == ring_link::LEVEL_FULL);
  sendLevel(64, now += 1);
  send(live(), now += 20);
  assert(g_level == 64 && channelTotal() > 0);
  at(now += 600);
  assert(g_level == ring_link::LEVEL_FULL);
}

// The startup comet (SEG-270): white, at its own brightness, through the
// silence of a console being reflashed, then into what the app shows.
static void startingComet() {
  uint32_t now = 200000;
  ring_link::RingState starting;
  starting.flags = ring_link::FLAG_STARTING;
  sendLevel(20, now);  // the app's level is not the startup lights'
  send(starting, now += 20);
  hold(starting, now, ring_link::STARTING_RISE_MS);
  uint32_t peak = 0;
  for (unsigned i = 0; i < RING_N; ++i) {
    const uint32_t p = shown(i);
    assert((p >> 16) == (p & 255) && ((p >> 8) & 255) == (p & 255));
    if ((p & 255) > peak) peak = p & 255;
  }
  assert(peak >= ring_link::STARTING_PEAK - 2 && peak <= ring_link::STARTING_PEAK);
  at(now += 10000);
  assert(channelTotal() > 0);
  const auto head = [] {
    unsigned at = 0;
    for (unsigned i = 1; i < RING_N; ++i) if (shown(i) > shown(at)) at = i;
    return at;
  };
  const unsigned was = head();
  at(now += 300);
  assert(head() != was);  // still turning
  // Live again: the comet mixes into the standby green.
  send(live(), now += 20);
  bool white = false;
  for (unsigned i = 0; i < RING_N; ++i) white |= (shown(i) & 255) > 0;
  assert(white);
  hold(live(), now, ring_link::STARTING_FADE_MS + 50);
  for (unsigned i = 0; i < RING_N; ++i) assert((shown(i) & 0xff00ff) == 0 && shown(i));
  // Starting with nobody left to say so ends.
  send(starting, now += 20);
  at(now += ring_link::STARTING_HOLD_MS + 20);
  at(now += ring_link::STARTING_FADE_MS + 20);
  expectDark();
}

static uint32_t lastSnapshot(int index) {
  ring_link::Parser parser;
  uint32_t value = 0;
  for (const auto &frame : ringLink.sent) {
    for (const uint8_t byte : frame) {
      uint8_t type;
      const uint8_t *payload;
      if (parser.push(byte, type, payload) && type == ring_link::INPUT_STATE)
        value = ring_link::get32(payload + index * 4);
    }
  }
  assert(parser.dropped == 0);
  return value;
}

static void turn(int clicks) {
  // ACZ11 clockwise: 11 -> 01 -> 00 -> 10 -> 11, A as the high bit.
  static const uint8_t cw[4] = {1, 0, 2, 3}, ccw[4] = {2, 0, 1, 3};
  for (int c = 0; c < (clicks < 0 ? -clicks : clicks); ++c) {
    for (const uint8_t state : clicks > 0 ? cw : ccw) {
      fake_arduino::digital[PIN_ENC_A] = state >> 1;
      fake_arduino::digital[PIN_ENC_B] = state & 1;
      encoderSample();
    }
  }
}

static void inputSnapshots() {
  uint32_t now = 300000;
  ringLink.sent.clear();
  at(now += 20);
  const uint32_t start = lastSnapshot(1);
  assert(lastSnapshot(0) == rp2040.nonce);
  turn(3);
  at(now += 20);
  assert(lastSnapshot(1) == start + 3);
  turn(-5);
  at(now += 20);
  assert(lastSnapshot(1) == start - 2);
  // A half click, reversed by contact bounce, counts nothing.
  fake_arduino::digital[PIN_ENC_A] = 0;
  encoderSample();
  fake_arduino::digital[PIN_ENC_A] = 1;
  encoderSample();
  at(now += 20);
  assert(lastSnapshot(1) == start - 2);
  // The button: an edge counts once it has held for 8 ms; odd means pressed.
  const uint32_t edges = lastSnapshot(2);
  fake_arduino::digital[PIN_ENC_SW] = LOW;
  at(now += 4);
  at(now += 10);
  at(now += 20);
  assert(lastSnapshot(2) == edges + 1);
  fake_arduino::digital[PIN_ENC_SW] = HIGH;
  at(now += 4);
  at(now += 10);
  at(now += 20);
  assert(lastSnapshot(2) == edges + 2);
}

int main() {
  fake_arduino::digital[PIN_ENC_A] = fake_arduino::digital[PIN_ENC_B] = HIGH;
  fake_arduino::digital[PIN_ENC_SW] = HIGH;
  setup();
  cometProfile();
  cometOutput();
  lifecycle();
  startingComet();
  inputSnapshots();
  std::puts("Ring carrier: 35-pixel comet, breathe, gain arc, no total limit, startup comet, dimming, LED level, lifecycle and input snapshots: ALL PASSED");
}
