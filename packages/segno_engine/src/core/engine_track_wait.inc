/* Included by engine_process.c.
 *
 * Track start and Track stop (SEG-201): a Play that waits for the loop's next
 * top, and a stop of one track that waits for its pass to end, fades it out,
 * or waits for the end of its capture. At most one of them waits on a track
 * (le_engine.wait[t].kind); e->waits has a bit for each, so a rig with none
 * pays one compare a frame.
 *
 * A waiting Play is not logged: a capture hears the track from its landing,
 * where the LE_CMD_PLAY is logged. A stop logs its LE_CMD_STOP when it lands,
 * and its fade as the Fade facts a pedal's Fade logs. */

static void le_one_shot_stop(le_engine* e, le_track* t, int32_t ch,
                             uint64_t frame);

static int le_state_sounds(int32_t st) {
  return st == LE_TRACK_PLAYING || st == LE_TRACK_OVERDUBBING;
}

static void le_wait_set(le_engine* e, int32_t ch, int32_t kind) {
  le_track_wait* w = &e->wait[ch];
  w->kind = kind;
  w->elapsed = 0;
  w->total = 0;
  if (kind != LE_WAIT_NONE) {
    e->waits |= 1u << ch;
  } else {
    e->waits &= ~(1u << ch);
  }
  if (kind == LE_WAIT_START) {
    e->start_waits |= 1u << ch;
  } else {
    e->start_waits &= ~(1u << ch);
  }
}

/* Forgets what waits on [ch]. A fade-out under way goes on to silence; its
 * Fade comes back in le_stop_fades_settle. */
static void le_wait_drop(le_engine* e, int32_t ch) {
  if (e->waits & (1u << ch)) le_wait_set(e, ch, LE_WAIT_NONE);
}

/* Something else starts or replaces the rig's loops. */
static void le_waits_drop_all(le_engine* e) {
  for (int32_t c = 0; e->waits != 0u && c < e->track_count; ++c) {
    le_wait_drop(e, c);
  }
}

/* What was about to start does not. */
static void le_start_waits_drop(le_engine* e) {
  for (int32_t c = 0; e->start_waits != 0u && c < e->track_count; ++c) {
    if (e->wait[c].kind == LE_WAIT_START) le_wait_drop(e, c);
  }
}

/* Calls off the stop waiting on [ch], and with it the ones that would have
 * landed with it: each track plays on, one that was fading back at the pace
 * it faded out. Returns whether one waited. */
static int le_stop_wait_cancel(le_engine* e, int32_t ch, uint64_t frame) {
  const int32_t kind = e->wait[ch].kind;
  if (kind == LE_WAIT_NONE || kind == LE_WAIT_START) return 0;
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track_wait* w = &e->wait[c];
    if (c != ch && (w->kind == LE_WAIT_NONE || w->kind == LE_WAIT_START ||
                    w->lead != ch)) {
      continue;
    }
    if (w->fade_kept) {
      le_track* t = &e->tracks[c];
      w->fade_kept = 0;
      t->fade.target = w->keep.target;
      t->fade.frames = 0;
      le_fade_log(e, c, frame);
    }
    if (w->kind == LE_WAIT_GRID) {
      /* The capture ends on the grid as an unparked one does. */
      e->tracks[c].park = 0;
    }
    le_wait_set(e, c, LE_WAIT_NONE);
  }
  return 1;
}

/* Calls off whatever waits on [ch]. Returns whether something did. */
static int le_wait_call_off(le_engine* e, int32_t ch, uint64_t frame) {
  if (e->wait[ch].kind == LE_WAIT_START) {
    le_wait_drop(e, ch);
    return 1;
  }
  return le_stop_wait_cancel(e, ch, frame);
}

/* Stops [ch] now, whatever the stop waited for. The section handoff is left
 * alone: a request waiting on this track is judged where it would land, as
 * after an automatic end. */
static void le_stop_land_one(le_engine* e, int32_t ch, uint64_t frame) {
  le_track* t = &e->tracks[ch];
  const int32_t st = load_i32(&t->a_state);
  const int ended = e->wait[ch].kind == LE_WAIT_END;
  le_wait_drop(e, ch);
  t->park = 0;
  /* A punch-in queued on it would start it again; a take's armed end is this
   * one. */
  if (t->pending_record) le_handoff_disarm(e, ch);
  if (st == LE_TRACK_RECORDING) {
    le_plog_push(e, frame, (le_command){.code = LE_CMD_STOP, .arg_i = ch});
    handle_stop(e, ch, frame);
    return;
  }
  if (!le_state_sounds(st)) return;
  if (st == LE_TRACK_OVERDUBBING) le_dub_stop_tail(e, t);
  if (ended && load_i32(&t->a_one_shot)) {
    le_one_shot_stop(e, t, ch, frame); /* where Once ends it */
    return;
  }
  le_plog_push(e, frame, (le_command){.code = LE_CMD_STOP, .arg_i = ch});
  store_i32(&t->a_state, LE_TRACK_STOPPED);
  le_consume_pending_mutes(e, t, LE_TRACK_STOPPED, 1, frame);
}

/* Lands the stop on [ch] and on the tracks that stop with it. */
static void le_stop_land(le_engine* e, int32_t ch, int all, uint64_t frame) {
  uint32_t stopped = 0u;
  for (int32_t c = 0; c < e->track_count; ++c) {
    const le_track_wait* w = &e->wait[c];
    const int member = w->kind != LE_WAIT_NONE && w->kind != LE_WAIT_START &&
                       w->lead == ch;
    if (c != ch && !member) continue;
    stopped |= 1u << c;
    le_stop_land_one(e, c, frame);
  }
  if (!all) e->stops_landed |= stopped;
}

/* Once every stop of a frame has landed: what stopped while the rest plays
 * on stays stopped when the rig later starts again (le_unpark_stopped).
 * Stops that together leave the rig still leave nothing behind. */
static void le_stops_settle(le_engine* e) {
  const uint32_t stopped = e->stops_landed;
  e->stops_landed = 0u;
  if (le_transport_held(e)) return;
  for (int32_t c = 0; c < e->track_count; ++c) {
    if ((stopped & (1u << c)) &&
        load_i32(&e->tracks[c].a_state) == LE_TRACK_STOPPED) {
      e->wait[c].alone = 1;
    }
  }
}

static void le_stop_fade_begin(le_engine* e, int32_t ch, float seconds,
                               uint64_t frame) {
  le_track* t = &e->tracks[ch];
  le_track_wait* w = &e->wait[ch];
  if (load_i32(&t->a_state) == LE_TRACK_OVERDUBBING) {
    /* The pass ends here: a fade-out never fades what is still written. */
    le_dub_stop_tail(e, t);
    store_i32(&t->a_state, LE_TRACK_PLAYING);
    le_consume_pending_mutes(e, t, LE_TRACK_PLAYING, 1, frame);
  }
  if (t->pending_record) le_handoff_disarm(e, ch); /* nor starts one */
  if (!w->fade_kept) {
    /* A Fade still under way comes back where it was going. */
    w->keep = (le_fade){t->fade.target, t->fade.target, t->fade.seconds};
    w->fade_kept = 1;
  }
  t->fade.target = 0;
  t->fade.seconds = seconds;
  t->fade.frames = 0;
  le_fade_log(e, ch, frame);
}

/* The highest Fade level among the running tracks that stop with [ch], itself
 * included; with [all], every running track. */
static double le_stop_fade_level(le_engine* e, int32_t ch, int all) {
  double most = 0;
  for (int32_t c = 0; c < e->track_count; ++c) {
    const le_track_wait* w = &e->wait[c];
    if (c != ch && !all &&
        (w->kind == LE_WAIT_NONE || w->kind == LE_WAIT_START ||
         w->lead != ch)) {
      continue;
    }
    if (!le_state_sounds(load_i32(&e->tracks[c].a_state))) continue;
    if (e->tracks[c].fade.amount > most) most = e->tracks[c].fade.amount;
  }
  return most;
}

/* Starts the stop of [ch], which is not waiting for the grid any more. With
 * [all], every running track stops with it. */
static void le_stop_begin(le_engine* e, int32_t ch, int32_t when, int all,
                          float seconds, uint64_t frame) {
  le_track* t = &e->tracks[ch];
  const int32_t st = load_i32(&t->a_state);
  const le_loop_clock* clock =
      e->clock.length > 0 ? &e->clock : &t->free_clock;
  const double level =
      when == LE_STOP_FADE ? le_stop_fade_level(e, ch, all) : 0;
  if (st == LE_TRACK_RECORDING ||
      (when == LE_STOP_END && clock->length <= 0) ||
      (when == LE_STOP_FADE &&
       (!(seconds >= LE_FADE_MIN_SECONDS) || !(level > 0)))) {
    when = LE_STOP_NOW;
  }
  for (int32_t c = 0; all && c < e->track_count; ++c) {
    const int32_t s = load_i32(&e->tracks[c].a_state);
    if (e->wait[c].kind == LE_WAIT_START) le_wait_drop(e, c);
    if (c == ch || (!le_state_sounds(s) && s != LE_TRACK_RECORDING)) continue;
    e->wait[c].lead = ch;
    const int fades = when == LE_STOP_FADE && le_state_sounds(s);
    if (e->wait[c].kind == LE_WAIT_NONE || fades) {
      le_wait_set(e, c, LE_WAIT_WITH);
    }
    if (fades) le_stop_fade_begin(e, c, seconds, frame);
  }
  e->wait[ch].lead = ch;
  e->wait[ch].all = all;
  if (when == LE_STOP_NOW) {
    le_stop_land(e, ch, all, frame);
    return;
  }
  if (when == LE_STOP_FADE) {
    le_stop_fade_begin(e, ch, seconds, frame);
    le_wait_set(e, ch, LE_WAIT_FADE);
    e->wait[ch].total = (int64_t)ceil(
        level * seconds *
        (e->sample_rate > 0 ? e->sample_rate : 48000));
    return;
  }
  le_wait_set(e, ch, LE_WAIT_END);
}

/* LE_CMD_STOP_TRACK. A press on a track whose stop already waits stops it
 * now; one on a track whose Play waits calls that off. */
static void le_stop_track(le_engine* e, const le_command* cmd,
                          uint64_t frame) {
  const int32_t ch = cmd->stop_track.channel;
  if (!valid_channel(e, ch)) return;
  le_track* t = &e->tracks[ch];
  /* The control side forgets the arm of a track it stops without the grid
   * (le_engine_stop_track_when), so it goes here whatever else the press
   * does. */
  if (!cmd->stop_track.grid && t->pending_record) le_handoff_disarm(e, ch);
  if (le_cancel_count_in(e, frame)) return;
  if (e->wait[ch].kind == LE_WAIT_START) {
    le_wait_drop(e, ch);
    return;
  }
  if (e->waits & (1u << ch)) {
    /* A track that stops with another ends on its own here. */
    le_stop_land(e, ch, e->wait[ch].lead == ch && e->wait[ch].all, frame);
    return;
  }
  const int32_t st = load_i32(&t->a_state);
  const int target = ch == e->song_target;
  if (target || ch == e->song_source) le_handoff_drop(e);
  if (target || (!le_state_sounds(st) && st != LE_TRACK_RECORDING)) return;
  /* Every other take is phased on the primary in Sync: with it gone the loop
   * is over (SEG-201, owner's decision). */
  const int all = cmd->stop_track.all ||
                  (load_i32(&e->a_looper_mode) == LE_LOOPER_MODE_SYNC &&
                   load_i32(&e->a_primary_track) == ch);
  /* A take ends in its stop: there is no pass to play out or to fade. */
  const int32_t when =
      st == LE_TRACK_RECORDING ? LE_STOP_NOW : cmd->stop_track.when;
  if (cmd->stop_track.grid && st != LE_TRACK_PLAYING) {
    /* Record timing ends the capture on its grid. The end may land at once
     * (le_live_subdiv_ratio's boundary behind), and the stop then follows. */
    if (!t->pending_record || t->pending_trigger != 0) {
      const le_command arm = {.code = LE_CMD_ARM, .arg_i = ch};
      apply_command(e, &arm, frame);
    }
    if (t->pending_record && t->pending_trigger == 0) {
      t->park = LE_PARK_ARMED; /* no lane bit: a mute still punches out */
      le_wait_set(e, ch, LE_WAIT_GRID);
      e->wait[ch].lead = ch;
      e->wait[ch].all = all;
      e->wait[ch].when = when;
      e->wait[ch].seconds = cmd->stop_track.seconds;
      return;
    }
  } else if (t->pending_record) {
    le_handoff_disarm(e, ch);
  }
  le_stop_begin(e, ch, when, all, cmd->stop_track.seconds, frame);
}

/* The capture's armed end that a stop of [ch] waited for has come. */
static void le_stop_grid_fire(le_engine* e, int32_t ch, uint64_t frame) {
  const le_track_wait w = e->wait[ch];
  le_wait_drop(e, ch);
  e->tracks[ch].park = 0;
  e->fire_after_mix = 1;
  le_stop_begin(e, ch, w.when, w.all, w.seconds, frame);
  e->fire_after_mix = 0;
}

/* How long after the loop's top a Play still counts as on it: a press a
 * little behind the beat, and the later Plays of one press that starts
 * several tracks from a stopped rig, whose first set the loop going. */
#define LE_START_LATE_MS 30

/* The frames since the loop's top while a Play still counts as on it; 0 on
 * the top itself, and -1 past that. */
static int32_t le_start_late(le_engine* e) {
  if (e->launch_committing || e->clock.length <= 0) return 0;
  int32_t most = e->clock.length / 16;
  const int32_t rate = e->sample_rate > 0 ? e->sample_rate : 48000;
  if (most > rate / 1000 * LE_START_LATE_MS) {
    most = rate / 1000 * LE_START_LATE_MS;
  }
  return e->clock.position <= most ? e->clock.position : -1;
}

/* A Play on stopped track [ch] that starts on the loop's next top. Returns 0
 * when it starts now instead: the rig is held at the top, the top has only
 * just passed, or no loop is shared (Free and Song). */
static int le_start_wait(le_engine* e, int32_t ch) {
  if (!e->wait[ch].from_top || e->launch_committing || e->clock.length <= 0 ||
      load_i32(&e->tracks[ch].lanes[0].a_len) <= 0 || le_transport_held(e) ||
      le_start_late(e) >= 0) {
    return 0;
  }
  if (le_section(e, ch)) {
    /* One section starts: the last one asked for. */
    for (int32_t c = 0; c < e->track_count; ++c) {
      if (c != ch && e->wait[c].kind == LE_WAIT_START && le_section(e, c)) {
        le_wait_drop(e, c);
      }
    }
  }
  le_wait_set(e, ch, LE_WAIT_START);
  return 1;
}

/* The loop's top: every waiting Play starts. Before the stops that land on
 * the same top, so the rig never reads held between them. */
static void le_start_waits_land(le_engine* e, uint64_t frame) {
  for (int32_t c = 0; c < e->track_count; ++c) {
    if (e->wait[c].kind != LE_WAIT_START) continue;
    le_track* t = &e->tracks[c];
    if (load_i32(&t->a_state) == LE_TRACK_STOPPED && le_section(e, c) &&
        le_handoff_wait(e, c, 0)) {
      le_wait_drop(e, c); /* a section began meanwhile: it plays after it */
      continue;
    }
    /* Still marked while it starts, so a rig nothing else runs in does not
     * read held and bring its other tracks back. */
    if (load_i32(&t->a_state) == LE_TRACK_STOPPED) {
      le_plog_push(e, frame, (le_command){.code = LE_CMD_PLAY, .arg_i = c});
      le_play_now(e, c, frame);
    }
    le_wait_drop(e, c);
  }
}

/* A stop of [ch] waiting for its pass, on a frame its clock ticked. */
static void le_stop_wait_edge(le_engine* e, int32_t ch, uint64_t frame) {
  if (e->wait[ch].kind == LE_WAIT_END &&
      le_track_lap_edge(e, &e->tracks[ch])) {
    le_stop_land(e, ch, e->wait[ch].all, frame);
  }
}

/* A stop of [ch] whose fade-out reached silence, on every track that stops
 * with it. A section asked to follow it
 * need not wait for a pass nobody hears: Song starts it now, and Band on the
 * loop's top, or now if nothing else runs the loop. */
static void le_stop_wait_faded(le_engine* e, int32_t ch, uint64_t frame) {
  if (e->wait[ch].kind != LE_WAIT_FADE ||
      le_stop_fade_level(e, ch, 0) > 0) {
    return;
  }
  const int all = e->wait[ch].all;
  if (!all && ch == e->song_source && le_song_queue_valid(e)) {
    int others = 0;
    for (int32_t c = 0; c < e->track_count; ++c) {
      others |= c != ch && le_state_sounds(load_i32(&e->tracks[c].a_state));
    }
    if (load_i32(&e->a_looper_mode) == LE_LOOPER_MODE_SONG || !others) {
      le_song_commit(e, frame);
      return;
    }
    e->song_edge = 1;
  }
  le_stop_land(e, ch, all, frame);
}

/* Once a block, after the commands: a track whose fade-out ended in a stop
 * takes its own Fade back. It waits for the Stop's own fade to end, then
 * drops the effect tails, which the fade had already silenced and which
 * would otherwise sound again. A track that runs again before that takes it
 * back at once. One track a block, since dropping tails clears the delay
 * memory. */
static void le_stop_fades_settle(le_engine* e, uint64_t frame) {
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track_wait* w = &e->wait[c];
    le_track* t = &e->tracks[c];
    const int32_t st = load_i32(&t->a_state);
    if (st != LE_TRACK_STOPPED) w->alone = 0;
    if (!w->fade_kept || w->kind != LE_WAIT_NONE) continue;
    if (st == LE_TRACK_STOPPED) {
      if (t->fade.amount > 0 && t->fade.seconds > LE_FADE_MIN_SECONDS) {
        /* Stopped mid-fade: silent as fast as a Stop is. */
        t->fade.seconds = LE_FADE_MIN_SECONDS;
        t->fade.frames = 0;
        le_fade_log(e, c, frame);
      }
      if (t->fade.amount > 0 || e->trk_play_gain[c] > 0.0f ||
          e->trk_tail_gain[c] > 0.0f) {
        continue;
      }
      for (int32_t l = 0; l < LE_MAX_LANES; ++l) {
        le_fx_state_clear_tails(&t->lanes[l].fx, t->lanes[l].a_fx_type,
                                e->fx_delay_frames);
      }
      le_fx_state_clear_tails(&t->bus.fx, t->bus.a_fx_type,
                              e->fx_delay_frames);
      le_plog_push(e, frame, (le_command){.code = LE_PLOG_TRACK_TAILS_CUT,
                                         .arg_i = c});
    }
    w->fade_kept = 0;
    t->fade = (le_fade){t->fade.amount, w->keep.target, LE_FADE_MIN_SECONDS};
    le_fade_log(e, c, frame);
    if (st == LE_TRACK_STOPPED) return;
  }
}

/* Publishes what waits on each track, once per block: the kind and the share
 * of the wait already played, in one word, so a reader never pairs one wait
 * with another's progress. A wait whose track moved on by another way is
 * dropped here. */
static void le_waits_publish(le_engine* e, uint32_t frames) {
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track_wait* w = &e->wait[c];
    if (w->kind != LE_WAIT_NONE) {
      const int32_t st = load_i32(&e->tracks[c].a_state);
      const int ok = w->kind == LE_WAIT_START
                         ? st == LE_TRACK_STOPPED && e->clock.length > 0
                     : w->kind == LE_WAIT_GRID
                         ? (e->tracks[c].park & LE_PARK_ARMED) != 0u &&
                               e->tracks[c].pending_record
                     : w->kind == LE_WAIT_WITH
                         ? (le_state_sounds(st) || st == LE_TRACK_RECORDING) &&
                               e->wait[w->lead].kind != LE_WAIT_NONE &&
                               e->wait[w->lead].kind != LE_WAIT_START
                         : le_state_sounds(st);
      if (!ok) le_wait_drop(e, c);
    }
    uint32_t word = 0u;
    if (w->kind != LE_WAIT_NONE) {
      w->elapsed += frames;
      const int32_t from = w->kind == LE_WAIT_WITH ? w->lead : c;
      const int32_t kind = e->wait[from].kind;
      int64_t left = -1;
      if (kind == LE_WAIT_START) {
        left = e->clock.length - e->clock.position;
      } else if (kind == LE_WAIT_END) {
        left = le_song_frames_to_lap_edge(e, &e->tracks[from]);
      } else if (kind == LE_WAIT_FADE) {
        left = e->wait[from].total - e->wait[from].elapsed;
      }
      uint32_t progress = 0u;
      if (left >= 0 || kind == LE_WAIT_FADE) {
        if (left < 1) left = 1;
        const uint64_t p = (uint64_t)w->elapsed * 0xFFFFFFu /
                           (uint64_t)(w->elapsed + left);
        progress = p < 0xFFFFFFu ? (uint32_t)p : 0xFFFFFEu;
      }
      /* A stop that waits for its capture's end shows as that armed end. */
      const uint32_t shown = kind == LE_WAIT_START  ? LE_TRACK_WAIT_START
                             : kind == LE_WAIT_END  ? LE_TRACK_WAIT_END
                             : kind == LE_WAIT_FADE ? LE_TRACK_WAIT_FADE
                                                    : LE_TRACK_WAIT_NONE;
      if (shown != LE_TRACK_WAIT_NONE) word = progress << 8 | shown;
    }
    atomic_store_explicit(&w->a_wait, word, memory_order_relaxed);
  }
}
