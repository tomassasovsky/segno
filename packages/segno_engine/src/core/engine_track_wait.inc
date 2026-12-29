/* Included by engine_process.c.
 *
 * Track start and Track stop (SEG-201): a Play that waits for the loop's next
 * top, and a stop that waits for its pass to end, fades out, or waits for the
 * end of a capture.
 *
 * A track holds at most one wait of its own (le_engine.wait[t].w). A stop of
 * the whole rig is one wait beside them (le_engine.stop_all): it names no
 * tracks, and takes along whatever runs when it lands, but for the tracks a
 * press called off (stop_all.spared). A stop goes away in two ways only: it
 * lands, or a press calls it off. le_stops_step moves them each frame, from
 * what the tracks do then, so it does not matter what ended a capture.
 * e->waits has a bit for each wait, so a rig with none pays one compare a
 * frame.
 *
 * A waiting Play is not logged: a capture hears the track from its landing,
 * where the LE_CMD_PLAY is logged. A stop logs its LE_CMD_STOP when it lands,
 * and its fade as the Fade facts a pedal's Fade logs. */

#define LE_WAIT_ALL_BIT (1u << LE_MAX_TRACKS)

static int le_state_sounds(int32_t st) {
  return st == LE_TRACK_PLAYING || st == LE_TRACK_OVERDUBBING;
}

static int le_state_runs(int32_t st) {
  return le_state_sounds(st) || st == LE_TRACK_RECORDING;
}

static void le_wait_set(le_engine* e, int32_t ch, int32_t kind) {
  e->wait[ch].w = (le_wait){.kind = kind};
  const uint32_t bit = 1u << ch;
  e->waits = kind != LE_WAIT_NONE ? e->waits | bit : e->waits & ~bit;
  e->start_waits =
      kind == LE_WAIT_START ? e->start_waits | bit : e->start_waits & ~bit;
}

/* Forgets what waits on [ch]. A fade-out under way goes on to silence; its
 * Fade comes back in le_stop_fades_settle. */
static void le_wait_drop(le_engine* e, int32_t ch) {
  e->wait[ch].fading = 0;
  if (e->waits & (1u << ch)) le_wait_set(e, ch, LE_WAIT_NONE);
}

/* The rig's stop has landed, or nothing it could stop runs any more. */
static void le_stop_all_drop(le_engine* e) {
  e->stop_all.w.kind = LE_WAIT_NONE;
  e->waits &= ~LE_WAIT_ALL_BIT;
}

/* Something else starts or replaces the rig's loops. */
static void le_waits_drop_all(le_engine* e) {
  le_stop_all_drop(e);
  for (int32_t c = 0; c < e->track_count; ++c) le_wait_drop(e, c);
}

/* What was about to start does not. */
static void le_start_waits_drop(le_engine* e) {
  for (int32_t c = 0; e->start_waits != 0u && c < e->track_count; ++c) {
    if (e->wait[c].w.kind == LE_WAIT_START) le_wait_drop(e, c);
  }
}

/* Whether a stop of the whole rig takes [ch] along. */
static int le_stop_all_takes(le_engine* e, int32_t ch) {
  return !(e->stop_all.spared & (1u << ch)) &&
         le_state_runs(load_i32(&e->tracks[ch].a_state));
}

static int le_in_stop_all(le_engine* e, int32_t ch) {
  return (e->waits & LE_WAIT_ALL_BIT) != 0u && le_stop_all_takes(e, ch);
}

/* Whether a stop waits for the end of [ch]'s capture. */
static int le_stop_awaits_capture(le_engine* e, int32_t ch) {
  return e->wait[ch].w.kind == LE_WAIT_GRID ||
         ((e->waits & LE_WAIT_ALL_BIT) != 0u && e->stop_all.lead == ch &&
          e->stop_all.w.kind == LE_WAIT_GRID);
}

/* [ch] plays on: a stop that was fading it out gives its Fade back at the
 * pace it faded. */
static void le_stop_fade_undo(le_engine* e, int32_t ch, uint64_t frame) {
  le_track_wait* w = &e->wait[ch];
  if (!w->fading) return;
  w->fading = 0;
  w->fade_kept = 0;
  e->tracks[ch].fade.target = w->keep.target;
  e->tracks[ch].fade.frames = 0;
  le_fade_log(e, ch, frame);
}

/* A press on [ch] calls off the rig's stop: all of it on the track it was
 * asked on, and [ch]'s share of it on any other. */
static void le_stop_all_call_off(le_engine* e, int32_t ch, uint64_t frame) {
  if (e->stop_all.lead != ch) {
    e->stop_all.spared |= 1u << ch;
    return;
  }
  le_stop_all_drop(e);
  for (int32_t c = 0; c < e->track_count; ++c) {
    if (e->wait[c].w.kind != LE_WAIT_FADE) le_stop_fade_undo(e, c, frame);
  }
}

/* A press on [ch] calls off whatever waits on it. Returns whether something
 * did. */
static int le_wait_call_off(le_engine* e, int32_t ch, uint64_t frame) {
  const int own = e->wait[ch].w.kind != LE_WAIT_NONE;
  const int all = le_in_stop_all(e, ch);
  if (all) le_stop_all_call_off(e, ch, frame);
  if (own) le_wait_set(e, ch, LE_WAIT_NONE);
  if (own || all) le_stop_fade_undo(e, ch, frame);
  return own || all;
}

/* The player's Fade takes [ch] over from a stop that was fading it out. A
 * stop that waits for the pass or the capture to end keeps waiting. */
static void le_stop_fade_take_over(le_engine* e, int32_t ch, uint64_t frame) {
  le_track_wait* w = &e->wait[ch];
  if (w->fading) {
    if (e->stop_all.w.kind == LE_WAIT_FADE && le_in_stop_all(e, ch)) {
      le_stop_all_call_off(e, ch, frame);
    }
    if (w->w.kind == LE_WAIT_FADE) le_wait_set(e, ch, LE_WAIT_NONE);
  }
  if (w->fade_kept) e->tracks[ch].fade.target = w->keep.target;
  w->fading = 0;
  w->fade_kept = 0;
}

/* Stops running track [ch] now. With [ended], its pass is over: where Once
 * ends it. */
static void le_stop_land_one(le_engine* e, int32_t ch, int ended,
                             uint64_t frame) {
  le_track* t = &e->tracks[ch];
  le_wait_drop(e, ch);
  /* A punch-in queued on it would start it again; a take's armed end is this
   * one. */
  if (t->pending_record) le_handoff_disarm(e, ch);
  if (ended && load_i32(&t->a_one_shot)) {
    if (load_i32(&t->a_state) == LE_TRACK_OVERDUBBING) le_dub_stop_tail(e, t);
    le_one_shot_stop(e, t, ch, frame);
    return;
  }
  le_plog_push(e, frame, (le_command){.code = LE_CMD_STOP, .arg_i = ch});
  le_stop_now(e, ch, frame);
}

/* Lands the stop of running track [ch] alone. A section asked to follow it
 * need not wait for a pass nobody hears: Song starts it now, and Band on the
 * loop's next top, which the clock runs on to (le_wait_runs_loop). */
static void le_stop_land(le_engine* e, int32_t ch, int ended, uint64_t frame) {
  if (ch == e->song_source && le_song_queue_valid(e)) {
    if (load_i32(&e->a_looper_mode) == LE_LOOPER_MODE_SONG) {
      le_song_commit(e, frame + 1); /* this frame was mixed already */
      return;
    }
    e->song_edge = 2;
  }
  le_stop_land_one(e, ch, ended, frame);
  e->stops_landed |= 1u << ch;
}

/* Lands the rig's stop: everything that runs, and what was about to start,
 * but for what was called off. */
static void le_stop_all_land(le_engine* e, uint64_t frame) {
  const int32_t follow =
      e->stop_all.w.kind == LE_WAIT_END ? e->stop_all.follow : -1;
  le_stop_all_drop(e);
  le_handoff_drop(e);
  le_start_waits_drop(e);
  for (int32_t c = 0; c < e->track_count; ++c) {
    if (!le_stop_all_takes(e, c)) continue;
    /* One with a stop of its own was stopped alone, whichever lands first. */
    if (e->waits & (1u << c)) e->stops_landed |= 1u << c;
    le_stop_land_one(e, c, c == follow, frame);
  }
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
  w->fading = 1;
  t->fade.target = 0;
  t->fade.seconds = seconds;
  t->fade.frames = 0;
  le_fade_log(e, ch, frame);
}

/* The frames a fade-out from [level] takes at [seconds] from full. */
static int64_t le_stop_fade_frames(le_engine* e, double level, float seconds) {
  return (int64_t)ceil(level * seconds *
                       (e->sample_rate > 0 ? e->sample_rate : 48000));
}

static void le_stop_all_begin(le_engine* e, int32_t when, float seconds,
                              uint64_t frame);

/* Starts the stop of running track [ch] alone. With [last] nothing else is
 * heard: a stop that lands at once is the whole rig's. */
static void le_stop_begin(le_engine* e, int32_t ch, int32_t when,
                          float seconds, int last, uint64_t frame) {
  le_track* t = &e->tracks[ch];
  const le_loop_clock* clock =
      e->clock.length > 0 ? &e->clock : &t->free_clock;
  const int sounds = le_state_sounds(load_i32(&t->a_state));
  if (sounds && when == LE_STOP_END && clock->length > 0) {
    le_wait_set(e, ch, LE_WAIT_END);
  } else if (sounds && when == LE_STOP_FADE &&
             seconds >= LE_FADE_MIN_SECONDS && t->fade.amount > 0) {
    le_wait_set(e, ch, LE_WAIT_FADE);
    e->wait[ch].w.total = le_stop_fade_frames(e, t->fade.amount, seconds);
    le_stop_fade_begin(e, ch, seconds, frame);
  } else if (last) {
    e->stop_all.spared = 0u;
    e->stop_all.lead = ch;
    le_stop_all_begin(e, LE_STOP_NOW, 0.0f, frame);
  } else {
    le_stop_land(e, ch, 0, frame);
  }
}

/* The track whose pass the rig's stop plays out: the one it was asked on, or
 * once that no longer sounds the one whose pass ends last. -1 for none. */
static int32_t le_stop_all_follow(le_engine* e) {
  int32_t follow = -1;
  int64_t most = 0;
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    if (!le_stop_all_takes(e, c) || !le_state_sounds(load_i32(&t->a_state)) ||
        (e->clock.length <= 0 && t->free_clock.length <= 0)) {
      continue;
    }
    if (c == e->stop_all.lead) return c;
    const int64_t left = le_song_frames_to_lap_edge(e, t);
    if (follow < 0 || left > most) {
      follow = c;
      most = left;
    }
  }
  return follow;
}

/* The track an End of the whole rig follows is out of it: another one is.
 * After a block's commands too, so that a press in a pass's last frame leaves
 * the others the end they are about to reach. */
static void le_stop_all_refollow(le_engine* e) {
  const int32_t f = e->stop_all.follow;
  if (e->stop_all.w.kind != LE_WAIT_END ||
      (f >= 0 && le_stop_all_takes(e, f) &&
       le_state_sounds(load_i32(&e->tracks[f].a_state)))) {
    return;
  }
  e->stop_all.follow = le_stop_all_follow(e);
}

static void le_stop_all_begin(le_engine* e, int32_t when, float seconds,
                              uint64_t frame) {
  e->stop_all.w = (le_wait){.kind = LE_WAIT_NONE};
  e->waits |= LE_WAIT_ALL_BIT;
  if (when == LE_STOP_END) {
    e->stop_all.follow = le_stop_all_follow(e);
    if (e->stop_all.follow >= 0) {
      e->stop_all.w.kind = LE_WAIT_END;
      return;
    }
  }
  if (when == LE_STOP_FADE && seconds >= LE_FADE_MIN_SECONDS) {
    double level = 0;
    for (int32_t c = 0; c < e->track_count; ++c) {
      le_track* t = &e->tracks[c];
      if (!le_stop_all_takes(e, c) ||
          !le_state_sounds(load_i32(&t->a_state))) {
        continue;
      }
      if (t->fade.amount > level) level = t->fade.amount;
      le_stop_fade_begin(e, c, seconds, frame);
    }
    if (level > 0) {
      e->stop_all.w.kind = LE_WAIT_FADE;
      e->stop_all.w.total = le_stop_fade_frames(e, level, seconds);
      return;
    }
  }
  le_stop_all_land(e, frame);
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
  const int starting = e->wait[ch].w.kind == LE_WAIT_START;
  const int runs = le_state_runs(load_i32(&t->a_state));
  if (starting) le_wait_drop(e, ch);
  if (ch == e->song_target || ch == e->song_source) le_handoff_drop(e);
  /* Every other take is phased on the primary in Sync: with it gone the loop
   * is over (SEG-201, owner's decision). */
  const int waits = (e->waits & LE_WAIT_ALL_BIT) != 0u;
  const int all = (waits && e->stop_all.lead == ch) ||
                  (runs && load_i32(&e->a_looper_mode) == LE_LOOPER_MODE_SYNC &&
                   load_i32(&e->a_primary_track) == ch);
  if (!all && !runs) return;
  /* A take ends in its stop: there is no pass to play out or to fade. */
  int32_t when = load_i32(&t->a_state) == LE_TRACK_RECORDING
                     ? LE_STOP_NOW
                     : cmd->stop_track.when;
  const int again = !starting && (e->wait[ch].w.kind != LE_WAIT_NONE ||
                                  (all ? waits : le_in_stop_all(e, ch)));
  if (again) when = LE_STOP_NOW;
  if (all) {
    le_start_waits_drop(e);
    if (!waits) e->stop_all.spared = 0u;
    e->stop_all.lead = ch;
  }
  if (cmd->stop_track.grid && !again &&
      le_state_captures(load_i32(&t->a_state))) {
    /* Record timing ends the capture on its grid, and the stop follows
     * (le_stops_step). The end may land at once (le_live_subdiv_ratio's
     * boundary behind). */
    if (!t->pending_record || t->pending_trigger != 0) {
      const le_command arm = {.code = LE_CMD_ARM, .arg_i = ch};
      apply_command(e, &arm, frame);
    }
    if (t->pending_record && t->pending_trigger == 0) {
      const le_wait w = {.kind = LE_WAIT_GRID,
                         .when = when,
                         .seconds = cmd->stop_track.seconds};
      if (all) {
        e->stop_all.w = w;
        e->waits |= LE_WAIT_ALL_BIT;
      } else {
        le_wait_set(e, ch, LE_WAIT_GRID);
        e->wait[ch].w = w;
      }
      return;
    }
  } else if (t->pending_record) {
    le_handoff_disarm(e, ch);
  }
  if (all) {
    le_stop_all_begin(e, when, cmd->stop_track.seconds, frame);
  } else {
    le_stop_begin(e, ch, when, cmd->stop_track.seconds, cmd->stop_track.last,
                  frame);
  }
}

/* Whether [ch]'s capture still runs to its armed end. */
static int le_capture_awaits_grid(le_engine* e, int32_t ch) {
  le_track* t = &e->tracks[ch];
  return le_state_captures(load_i32(&t->a_state)) && t->pending_record &&
         t->pending_trigger == 0;
}

/* The pass a stop plays out ended on this frame, on [ch]'s clock. */
static void le_stop_wait_edge(le_engine* e, int32_t ch, uint64_t frame) {
  const int all = e->stop_all.w.kind == LE_WAIT_END &&
                  e->stop_all.follow == ch && le_in_stop_all(e, ch);
  if ((!all && e->wait[ch].w.kind != LE_WAIT_END) ||
      !le_state_sounds(load_i32(&e->tracks[ch].a_state)) ||
      !le_track_lap_edge(e, &e->tracks[ch])) {
    return;
  }
  if (all) {
    le_stop_all_land(e, frame);
  } else {
    le_stop_land(e, ch, 1, frame);
  }
}

/* At the end of each frame a stop waits on: judged by what the tracks do now,
 * however they came to it. */
static void le_stops_step(le_engine* e, uint64_t frame) {
  e->fire_after_mix = 1;
  for (int32_t c = 0; c < e->track_count; ++c) {
    const le_wait w = e->wait[c].w;
    if (w.kind == LE_WAIT_NONE || w.kind == LE_WAIT_START) continue;
    const int32_t st = load_i32(&e->tracks[c].a_state);
    if (!le_state_runs(st)) {
      le_wait_drop(e, c); /* stopped or cleared by another way */
    } else if (w.kind == LE_WAIT_GRID) {
      if (le_capture_awaits_grid(e, c)) continue;
      le_wait_set(e, c, LE_WAIT_NONE);
      le_stop_begin(e, c, w.when, w.seconds, 0, frame);
    } else if (w.kind == LE_WAIT_FADE && !(e->tracks[c].fade.amount > 0)) {
      le_stop_land(e, c, 0, frame);
    }
  }
  if (e->waits & LE_WAIT_ALL_BIT) {
    const le_wait w = e->stop_all.w;
    int runs = 0;
    double level = 0;
    for (int32_t c = 0; c < e->track_count; ++c) {
      if (!le_stop_all_takes(e, c)) continue;
      runs = 1;
      if (e->wait[c].fading && e->tracks[c].fade.amount > level) {
        level = e->tracks[c].fade.amount;
      }
    }
    if (!runs) {
      le_stop_all_drop(e);
    } else if (w.kind == LE_WAIT_GRID) {
      if (!le_capture_awaits_grid(e, e->stop_all.lead)) {
        le_stop_all_begin(e, w.when, w.seconds, frame);
      }
    } else if (w.kind == LE_WAIT_END) {
      le_stop_all_refollow(e);
      if (e->stop_all.follow < 0) le_stop_all_land(e, frame);
    } else if (!(level > 0)) {
      le_stop_all_land(e, frame);
    }
  }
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
static int le_start_wait(le_engine* e, int32_t ch, uint64_t frame) {
  if (!e->wait[ch].from_top || e->launch_committing || e->clock.length <= 0) {
    return 0;
  }
  if (le_transport_held(e)) {
    /* What stopped the rig may have landed in this very block. */
    if (e->clock.position != 0) le_transport_park(e, frame);
    return 0;
  }
  if (load_i32(&e->tracks[ch].lanes[0].a_len) <= 0) return 0;
  if (le_start_late(e) >= 0) return 0;
  if (le_section(e, ch)) {
    /* One section starts: the last one asked for. */
    for (int32_t c = 0; c < e->track_count; ++c) {
      if (c != ch && e->wait[c].w.kind == LE_WAIT_START && le_section(e, c)) {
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
    if (e->wait[c].w.kind != LE_WAIT_START) continue;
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
    if (!w->fade_kept || (w->fading && le_state_sounds(st))) continue;
    w->fading = 0; /* stopped by its stop, or before it by another way */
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
    if (st == LE_TRACK_STOPPED) {
      t->fade = (le_fade){w->keep.target, w->keep.target, 0}; /* unheard */
      le_fade_log(e, c, frame);
      return;
    }
    t->fade = (le_fade){t->fade.amount, w->keep.target, LE_FADE_MIN_SECONDS};
    le_fade_log(e, c, frame);
  }
}

/* The frames until [w] lands, on track [ch]'s clock; -1 while it cannot be
 * told. */
static int64_t le_wait_frames_left(le_engine* e, const le_wait* w,
                                   int32_t ch) {
  switch (w->kind) {
    case LE_WAIT_START:
      return e->clock.length - e->clock.position;
    case LE_WAIT_END:
      return le_song_frames_to_lap_edge(e, &e->tracks[ch]);
    case LE_WAIT_FADE:
      return w->elapsed < w->total ? w->total - w->elapsed : 1;
    default:
      return -1;
  }
}

/* Publishes what waits on each track, once per block: the kind, the share of
 * the wait already played and the frames left, in one word, so a reader never
 * pairs one wait with another's progress. A track the rig's stop takes along shows that one,
 * unless it has one of its own. A stop that waits for its capture's end shows
 * as that armed end. */
static void le_waits_publish(le_engine* e, uint32_t frames) {
  if (e->waits & LE_WAIT_ALL_BIT) e->stop_all.w.elapsed += frames;
  for (int32_t c = 0; c < e->track_count; ++c) {
    const le_wait* w = &e->wait[c].w;
    int32_t on = c;
    if (w->kind == LE_WAIT_START &&
        (e->clock.length <= 0 ||
         load_i32(&e->tracks[c].a_state) != LE_TRACK_STOPPED)) {
      le_wait_drop(e, c); /* started or emptied by another way */
    }
    if (w->kind != LE_WAIT_NONE) {
      e->wait[c].w.elapsed += frames;
    } else if (le_in_stop_all(e, c)) {
      w = &e->stop_all.w;
      on = e->stop_all.follow;
    }
    uint64_t word = 0u;
    if (w->kind != LE_WAIT_NONE && w->kind != LE_WAIT_GRID) {
      int64_t left = le_wait_frames_left(e, w, on);
      if (left < 1) left = 1;
      const uint64_t p = (uint64_t)w->elapsed * 0xFFFFFFu /
                         (uint64_t)(w->elapsed + left);
      const uint32_t progress = p < 0xFFFFFFu ? (uint32_t)p : 0xFFFFFEu;
      const uint32_t shown = w->kind == LE_WAIT_START ? LE_TRACK_WAIT_START
                             : w->kind == LE_WAIT_END ? LE_TRACK_WAIT_END
                                                      : LE_TRACK_WAIT_FADE;
      word = (uint64_t)(left < INT32_MAX ? left : INT32_MAX) << 32 |
             progress << 8 | shown;
    }
    atomic_store_explicit(&e->wait[c].a_wait, word, memory_order_relaxed);
  }
}
