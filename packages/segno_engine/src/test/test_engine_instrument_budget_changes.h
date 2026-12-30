/* SEG-341: what waits in the line when its sound changes or goes away: nothing
 * of it plays later and nothing sticks. Included from test_engine_core.c after
 * test_engine_instrument_budget.h; the address checker runs it too. */

/* Notes and a pedal wait, then one thing happens; other keys then play. */
static void test_budget_line_when_the_sound_goes(void) {
  printf("test_budget_line_when_the_sound_goes\n");
  enum { RESET, PATCH, DEVICE, RACK, CLEAR, UNPLUG, ROOM_OFF, CASES };
  for (int32_t what = 0; what < CASES; ++what) {
    for (int32_t frames = 32; frames <= 256; frames *= 8) {
      bud b;
      bud_begin(&b, frames);
      if (what == RACK) {
        bud_rack(&b, 0, 2, 0, 0, 500.0f);
      } else {
        bud_device(&b, 0, LE_INST_DEVICE_DRIFT, 500.0f);
      }
      ins_capture c;
      ins_attach(b.e, &c, 3);
      le_inst_routes routes;
      memset(&routes, 0, sizeof(routes));
      ins_route(&routes, 0, 3, 0);
      CHECK(le_engine_set_instrument_routes(b.e, &routes) == LE_OK);
      bud_room(&b, 6000);
      ins_send(&c, 0xB0, 64, 127);
      for (int32_t i = 0; i < 12; ++i) ins_send(&c, 0x90, (uint8_t)(40 + i), 100);
      ins_send(&c, 0xB0, 64, 0);
      ins_send(&c, 0xB0, 64, 127);
      ins_pump(b.e, 32, 32, NULL);
      le_budget* line = b.e->inst_budget;
      CHECK(line->count > 0);
      switch (what) {
        case RESET: CHECK(le_engine_reset_instrument(b.e, 0) == LE_OK); break;
        case PATCH:
          CHECK(le_engine_set_instrument(b.e, 0, le_synth_patch_find("pad"), NULL) == LE_OK);
          break;
        case DEVICE:
          CHECK(le_engine_set_instrument_device(b.e, 0, LE_INST_DEVICE_OPERATOR, NULL) == LE_OK);
          break;
        case RACK:
          b.n = 0;
          bud_rack(&b, 0, 1, 0, 0, 500.0f);
          break;
        case CLEAR: CHECK(le_engine_set_instrument(b.e, 0, -1, NULL) == LE_OK); break;
        case UNPLUG: CHECK(le_engine_detach_midi_input(b.e, 3) == LE_OK); break;
        default: CHECK(le_engine_set_notes_room(b.e, 0) == LE_OK); break;
      }
      const uint64_t started = b.e->inst_clock;
      bud_run(&b, 1);
      CHECK(bud_line_empty(&b));
      if (what != ROOM_OFF) CHECK(b.e->inst_clock == started);
      bud_run(&b, 9600 / frames);
      if (what != ROOM_OFF) CHECK(b.e->inst_clock == started);
      /* the keys come up, and nothing plays on */
      for (int32_t i = 0; i < 12 && what != UNPLUG; ++i) ins_send(&c, 0x80, (uint8_t)(40 + i), 0);
      if (what != UNPLUG) ins_send(&c, 0xB0, 64, 0);
      bud_run(&b, 4 * INS_SR / frames);
      int32_t left = le_synth_active(b.e->synth, -1);
      for (int32_t i = 0; i < LE_INST_DEVICE_COUNT; ++i) {
        const le_inst_device* dv = &le_inst_devices[i];
        left += dv->active(le_instruments_device(b.e, dv->id, 0));
      }
      if (left > 0 || line->count > 0) printf("  case %d, %d frames: %d left\n", what, frames, left);
      CHECK(left == 0 && bud_line_empty(&b));
      if (what != UNPLUG) CHECK(le_engine_detach_midi_input(b.e, 3) == LE_OK);
      le_engine_destroy(b.e);
    }
  }
}
