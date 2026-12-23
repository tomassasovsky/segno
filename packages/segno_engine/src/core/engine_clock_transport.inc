/* Follow Play/Stop (#1228 Part 4, plan D9): the external clock's Start, Stop,
 * Continue and Song Position. Included by engine_process.c, which it reads as
 * a part of; everything here runs on the audio thread, at a block's start.
 *
 * Stop acts at once. Start and Continue end the captures at once and move the
 * loops on their downbeat, the first pulse after them: `le_clock_pulse` notes
 * it and `le_clock_transport_step` starts the loops in that block, or, when a
 * capture takes longer to close (a punch-out's fade, a first take running to
 * its bar line), as soon as it has. However late, the loops land where they
 * would be had they started on the downbeat, plus the output's latency, so
 * that what leaves the output is on the master's beat (D4).
 *
 * A take begun meanwhile (a press, an arm, the end of a count-in) waits in
 * the launch table and begins with them. Without a pulse for a quarter of a
 * second it waits no longer.
 *
 * No capture is cut or dropped: a take ends as a Stop press would end it, but
 * in Sync and Band it keeps the length that holds all of it.
 *
 * Also what losing the clock does, and the takes that wait for it (Part 5,
 * D5 and D10). */

static double le_clock_pulses_per_frame(le_engine* e);
static double le_clock_lap_frames(le_engine* e);
static int le_clock_turning(le_engine* e);
static int le_track_detached(le_engine* e, le_track* t);
static void le_clock_lock_anchor(le_engine* e, double k, double frac);

static void le_clock_set_resume(le_engine* e, uint32_t mask) {
  e->clock_resume = mask;
  atomic_store_explicit(&e->a_clock_resume_mask, mask, memory_order_relaxed);
}

/* Commands that start something, or replace the rig's loops. Made while a
 * Stop's place is held, they forget it and act on a rig stopped as usual. */
static int le_clock_press_releases(const le_engine* e, const le_command* cmd) {
  /* A take that waits for the clock waits beside the resume set. */
  if (cmd->code == LE_CMD_ARM && cmd->arg_f == LE_ARM_CLOCK) return 0;
  if (cmd->code == LE_CMD_RECORD_IMAGE &&
      cmd->record_image.action == LE_CMD_ARM &&
      cmd->record_image.trigger == LE_ARM_CLOCK) {
    return 0;
  }
  switch (cmd->code) {
    case LE_CMD_RECORD:
    case LE_CMD_RECORD_IMAGE:
    case LE_CMD_ARM:
    case LE_CMD_PLAY:
      return !e->clock_wait; /* else it begins with the loops */
    case LE_CMD_REDO_FROM_EMPTY:
    case LE_CMD_RESTORE_CLEAR:
    case LE_CMD_COMMIT_SESSION:
    case LE_CMD_SET_LOOPER_MODE:
    case LE_CMD_BOUNCE:
    case LE_CMD_BOUNCE_RECOVER:
      return 1;
    default:
      return 0;
  }
}

/* Forgets the resume set: the shared clock goes to the top, as it would have
 * at the Stop. Free and Song tracks keep their own places, as always. */
static void le_clock_hold_release(le_engine* e, uint64_t frame) {
  if (e->clock_resume == 0u) return;
  le_clock_set_resume(e, 0u);
  if (e->clock.length > 0 && le_transport_held(e)) {
    e->transport_held = 0; /* the park the hold put off, logged now */
    le_transport_park(e, frame);
  }
}

/* The downbeat came, or is not waited for any more: takes held for it begin. */
static void le_clock_wait_end(le_engine* e, uint64_t frame) {
  e->clock_wait = 0;
  if (e->count_in_total != LE_CLOCK_HELD_TAKES) return;
  le_clock_hold_release(e, frame);
  le_count_in_commit(e, frame);
}

/* The source changed, or Follow Play/Stop went off. */
static void le_clock_transport_reset(le_engine* e, uint64_t frame) {
  e->clock_action = 0;
  e->clock_launch = 0;
  e->clock_follow.mark = 0u;
  e->clock_takes = 0u;
  e->click_free_lead = 0;
  le_clock_wait_end(e, frame);
  le_clock_hold_release(e, frame);
}

static void le_clock_transport_log(le_engine* e, int32_t status,
                                   uint32_t tracks, uint64_t frame) {
  le_plog_push(e, frame, (le_command){.code = LE_PLOG_CLOCK_TRANSPORT,
      .clock_transport_log = {status, tracks, e->clock.position,
                              e->clock.length}});
}

/* A pulse of the source. The first after a Start or Continue is its
 * downbeat. */
static uint32_t le_clock_pulse(le_engine* e, uint64_t t_ns) {
  le_clock_follow* f = &e->clock_follow;
  const int ignored = f->have_last && t_ns < f->last_t; /* out of order */
  const uint32_t events = le_clock_follow_pulse(f, t_ns);
  if (ignored) return events;
  if (e->clock_action != 0) {
    e->clock_launch = e->clock_action;
    e->clock_action = 0;
    e->clock_bar_ns = t_ns;
    e->clock_bar_k = (int64_t)f->pulses - 1;
    f->mark = f->pulses;
  }
  return events;
}

/* Ends every capture for a Start or Continue; the track plays on. Repeated
 * while one closes, it changes nothing. */
static void le_clock_close_captures(le_engine* e, uint64_t frame) {
  e->clock_ending = 1;
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    const int32_t st = load_i32(&t->a_state);
    if (st != LE_TRACK_RECORDING && st != LE_TRACK_OVERDUBBING) continue;
    /* An end it was waiting for is this one. */
    t->pending_record = 0;
    t->pending_trigger = 0;
    t->park = 0;
    store_i32(&t->a_pending, 0);
    if (st == LE_TRACK_OVERDUBBING) {
      store_i32(&t->a_state, LE_TRACK_PLAYING);
      le_consume_pending_mutes(e, t, LE_TRACK_PLAYING, 1, frame);
    } else if (e->clock.length > 0) {
      finalize_new_track(e, t, LE_TRACK_PLAYING, frame, 1);
    } else if (t->bar_end_state > 0) {
      t->bar_end_state = LE_TRACK_PLAYING + 1; /* its bar line is set */
    } else if (!le_take_snap_press(e, t, c, LE_TRACK_PLAYING)) {
      request_master_finalize(e, t, LE_TRACK_PLAYING, frame);
    }
  }
  e->clock_ending = 0;
}

/* Ends every capture stopped, and with `all` stops the tracks that play too;
 * what was about to start is cancelled. Returns the tracks that were playing
 * or overdubbing. */
static uint32_t le_clock_halt(le_engine* e, int all, uint64_t frame) {
  e->clock_action = 0;
  e->clock_launch = 0;
  e->clock_wait = 0;
  e->clock_takes = 0u;
  e->clock_follow.mark = 0u;
  le_clock_lock_drop(e);
  if (e->count_in_total > 0) le_count_in_reset(e);
  le_song_cancel(e);
  uint32_t running = 0u, ends = 0u;
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    const int32_t st = load_i32(&t->a_state);
    if (st == LE_TRACK_PLAYING || st == LE_TRACK_OVERDUBBING) {
      running |= 1u << c;
    }
    if (!all && t->pending_record &&
        (st == LE_TRACK_OVERDUBBING ||
         (st == LE_TRACK_RECORDING && !e->rec_dub))) {
      ends |= 1u << c; /* a press has queued its end on the loops' grid */
      continue;
    }
    le_cancel_pending_gesture(t);
    t->park = 0;
  }
  e->clock_ending = 1;
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    const int32_t st = load_i32(&t->a_state);
    if (st != LE_TRACK_RECORDING && st != LE_TRACK_PLAYING &&
        st != LE_TRACK_OVERDUBBING) {
      continue;
    }
    /* A press has ended it into playback. One it would overdub after is
     * still capturing, and stops. */
    const int plays =
        (ends & (1u << c)) || t->bar_end_state == LE_TRACK_PLAYING + 1 ||
        (t->snap_end > 0 && t->snap_end_state == LE_TRACK_PLAYING) ||
        (t->xfade_capture > 0 && t->xfade_end_state == LE_TRACK_PLAYING);
    if (!all && (st == LE_TRACK_PLAYING || plays)) continue;
    /* A take already closing into playback ends stopped too. */
    t->xfade_end_state = LE_TRACK_STOPPED;
    t->snap_end_state = LE_TRACK_STOPPED;
    if (st == LE_TRACK_RECORDING && t->bar_end_state > 0) {
      /* It already runs to its bar line, whatever became of the clock. */
      t->bar_end_state = LE_TRACK_STOPPED + 1;
      continue;
    }
    le_plog_push(e, frame, (le_command){.code = LE_CMD_STOP, .arg_i = c});
    handle_stop(e, c, frame);
  }
  e->clock_ending = 0;
  return running;
}

static void le_clock_stop(le_engine* e, uint64_t frame) {
  const uint32_t running = le_clock_halt(e, 1, frame);
  if (running != 0u) { /* else a repeated Stop */
    le_clock_set_resume(e, running);
    e->clock_hold_k = (int64_t)e->clock_follow.pulses;
  }
  le_clock_transport_log(e, 0xFC, e->clock_resume, frame);
}

/* The clock was lost while Synced: captures end, stopped and whole, what was
 * about to start is cancelled, and the loops play on at the last tempo or
 * stop, as the player chose. A clock that comes back starts nothing. */
static void le_clock_lost(le_engine* e, uint64_t frame) {
  const int stop = e->clock_loss_policy == LE_CLOCK_LOSS_STOP_LOOPS;
  uint32_t takes = 0u;
  for (int32_t c = 0; c < e->track_count; ++c) {
    const int32_t st = load_i32(&e->tracks[c].a_state);
    if (st == LE_TRACK_RECORDING || st == LE_TRACK_OVERDUBBING) {
      takes |= 1u << c;
    }
  }
  e->clock_cut = 0u;
  const uint32_t running = le_clock_halt(e, stop, frame);
  if (stop && running != 0u && e->clock_follow_transport) {
    /* As a Stop from the master: its Continue plays them on. */
    le_clock_set_resume(e, running);
    e->clock_hold_k = -1;
    e->clock_hold_lead = 0.0;
  }
  atomic_store_explicit(&e->a_clock_cut_frames, e->clock_cut,
                        memory_order_relaxed);
  le_plog_push(e, frame, (le_command){.code = LE_PLOG_CLOCK_LOST,
      .clock_lost_log = {e->clock_loss_policy, takes, stop ? running : 0u,
                         e->clock_cut}});
}

static void le_clock_transport_byte(le_engine* e, uint8_t status,
                                    uint64_t now_ns, uint64_t frame) {
  if (status == 0xFCu) {
    le_clock_stop(e, frame);
    return;
  }
  e->clock_action = status;
  e->clock_launch = 0;
  e->clock_wait = 1;
  e->clock_wait_ns = now_ns;
  le_clock_close_captures(e, frame);
}

static void le_clock_run_on(le_loop_clock* c, uint64_t* laps, int64_t n) {
  if (c->length <= 0) return;
  const int64_t at = (int64_t)c->position + n;
  *laps += (uint64_t)(at / c->length);
  c->position = (int32_t)(at % c->length);
}

/* Puts the tracks in `mask` where they would be `at` frames after a start
 * from the top, and the shared clock with them. */
static void le_clock_place(le_engine* e, int64_t at, uint32_t mask) {
  const int shared = e->clock.length > 0;
  if (shared) {
    e->clock.position = 0;
    e->loop_iteration = 0;
  }
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    const int in = (mask & (1u << c)) != 0u;
    if (shared) {
      le_track_anchor_rebase(t);
    } else if (in) {
      t->free_clock.position = 0;
      t->free_iteration = 0;
    } else {
      continue;
    }
    if (in) {
      le_reset_track_playback(t);
      t->sounding_frames = (double)at * t->head.rate;
    }
    le_track_park_head(e, t);
    if (!shared) le_clock_run_on(&t->free_clock, &t->free_iteration, at);
  }
  if (shared) {
    le_clock_run_on(&e->clock, &e->loop_iteration, at);
    store_i32(&e->a_master_pos, e->clock.position);
  }
}

/* A time from the top of the song, in frames, folded into the loop: whole laps
 * plus the place in one. By the master's bars, not the loop's whole frames,
 * whose rounding would add up over a long song. */
static int64_t le_clock_song_place(le_engine* e, double at) {
  const int32_t len = e->clock.length;
  if (len <= 0) return llround(at);
  const double lap = le_clock_lap_frames(e);
  const double laps = floor(at / lap + 1e-9);
  return llround(laps * (double)len +
                 fmax(at - laps * lap, 0.0) * (double)len / lap);
}

/* Song Position Pointer: `value` sixteenth notes from the top of the song,
 * folded into the loop. It moves the place a Continue plays from. */
static void le_clock_song_position(le_engine* e, int32_t value) {
  int busy = !le_transport_held(e) || e->count_in_total > 0 ||
             e->clock_action != 0 || e->clock_launch != 0;
  for (int32_t c = 0; !busy && c < e->track_count; ++c) {
    busy = e->tracks[c].pending_record &&
           e->tracks[c].pending_trigger != LE_ARM_CLOCK;
  }
  if (busy) {
    atomic_fetch_add_explicit(&e->a_clock_spp_refused, 1u,
                              memory_order_relaxed);
    return;
  }
  const double ppf = le_clock_pulses_per_frame(e);
  if (e->clock_resume == 0u || !(ppf > 0.0)) return; /* nothing to place */
  const double at = (double)value * (LE_CLOCK_FOLLOW_PPQN / 4) / ppf;
  le_clock_place(e, le_clock_song_place(e, at), e->clock_resume);
  e->clock_hold_k = -1;
  e->clock_hold_lead = (double)e->output_latency_frames;
}

/* Whether what the captures left behind is written: moving a head before its
 * punch-out has faded, or before a take's seam is folded, would write into or
 * play the wrong place. All of it ends by itself, in milliseconds but for a
 * first take running to its bar line. */
static int le_clock_captures_closed(le_engine* e);

/* The track armed last, of those waiting for `trigger` (any with -1); -1 with
 * none. */
static int32_t le_clock_newest_arm(const le_engine* e, int32_t trigger) {
  int32_t newest = -1;
  for (int32_t c = 0; c < e->track_count; ++c) {
    const le_track* t = &e->tracks[c];
    if (!t->pending_record ||
        (trigger >= 0 && t->pending_trigger != trigger)) {
      continue;
    }
    if (newest < 0 || (int32_t)(t->arm_seq - e->tracks[newest].arm_seq) > 0) {
      newest = c;
    }
  }
  return newest;
}

/* Begins the take armed on `ch`. The clock is its count-in. */
static void le_clock_arm_begin(le_engine* e, int32_t ch, uint64_t frame) {
  le_track* t = &e->tracks[ch];
  t->pending_record = 0;
  t->pending_trigger = 0;
  store_i32(&t->a_pending, 0);
  e->launch_committing = 1;
  handle_record(e, ch, frame);
  e->launch_committing = 0;
}

/* The take on `ch` waits for the clock no more: it begins as one pressed now
 * would, after the sounding section, on the grid or at once. */
static void le_clock_arm_fire(le_engine* e, int32_t ch, uint64_t frame) {
  le_track* t = &e->tracks[ch];
  le_clock_hold_release(e, frame); /* as any Record that begins without it */
  if (le_handoff_section(e, ch) && le_handoff_convert_arm(e, ch, frame)) {
    return;
  }
  const int32_t timing = load_i32(&e->a_record_timing_track[ch]);
  const int quantized =
      (timing < 0 ? load_i32(&e->a_record_timing_default) : timing) != 0;
  if (e->clock.length > 0 && !le_transport_held(e) &&
      (quantized || le_sync_quantize_active(e, ch))) {
    le_handoff_set_arm(e, t, 0);
    return;
  }
  le_clock_arm_begin(e, ch, frame);
}

/* Record pressed on an empty track while the external clock is not there
 * (LE_CMD_ARM with LE_ARM_CLOCK). With Follow Play/Stop on it begins on the
 * downbeat of the next Start or Continue, else as the clock is Synced. One
 * waits at a time, the last pressed. */
static void le_clock_arm(le_engine* e, int32_t ch, uint64_t frame) {
  for (int32_t c = 0; c < e->track_count; ++c) {
    if (c != ch && e->tracks[c].pending_record &&
        e->tracks[c].pending_trigger == LE_ARM_CLOCK) {
      le_handoff_disarm(e, c);
    }
  }
  le_handoff_set_arm(e, &e->tracks[ch], LE_ARM_CLOCK);
  /* A clock that came since the press, or runs since a Start while the
   * follower still measures it, is not waited for. */
  if (e->clock_source < 0 ||
      (!e->clock_wait && (e->clock_follow.state == LE_CLOCK_FOLLOW_SYNCED ||
                          e->clock_follow.mark != 0u))) {
    le_clock_arm_fire(e, ch, frame);
  }
}

static int le_clock_captures_closed(le_engine* e) {
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    const int32_t st = load_i32(&t->a_state);
    if (st == LE_TRACK_RECORDING || st == LE_TRACK_OVERDUBBING ||
        t->od_gain != 0.0f || t->seam_capture > 0 || t->fold_left > 0) {
      return 0;
    }
  }
  return !le_clock_turning(e);
}

static int le_clock_playable(le_engine* e, le_track* t) {
  if (load_i32(&t->a_state) == LE_TRACK_EMPTY ||
      load_i32(&t->lanes[0].a_len) <= 0) {
    return 0;
  }
  /* A Song section with no clock of its own could never end its lap. */
  return load_i32(&e->a_looper_mode) != LE_LOOPER_MODE_SONG ||
         t->free_clock.length > 0;
}

/* The one section a Start plays in Song and Band (beside Band's primary):
 * one about to record, else the one waiting, sounding, stopped by the last
 * Stop or heard last, else the first. */
static int32_t le_clock_start_section(le_engine* e) {
  const int32_t primary = le_handoff_primary(e);
  int32_t section = -1;
  for (int i = 0; i < e->launch_count; ++i) {
    if (e->launch_order[i] != primary) section = e->launch_order[i];
  }
  if (section < 0) {
    const int32_t arm = le_clock_newest_arm(e, -1);
    if (arm != primary) section = arm;
  }
  if (section < 0) section = e->song_target;
  if (section < 0) section = le_handoff_source(e, -1);
  for (int32_t c = 0; section < 0 && c < e->track_count; ++c) {
    if (c != primary && (e->clock_resume & (1u << c)) &&
        le_clock_playable(e, &e->tracks[c])) {
      section = c;
    }
  }
  if (section < 0) section = e->song_last;
  for (int32_t c = 0; section < 0 && c < e->track_count; ++c) {
    if (c != primary && le_clock_playable(e, &e->tracks[c])) section = c;
  }
  return section;
}

/* A track the mixer last heard playing was moved: its old head fades out from
 * where it was. A Stop in this very block has not reached the mixer. */
static void le_clock_fade_move(le_engine* e, int32_t c, uint64_t frame) {
  le_track* t = &e->tracks[c];
  int32_t len;
  const int64_t pos = le_track_song_position(e, t, &len);
  const le_read_head head = t->head;
  const double index =
      le_head_wrap(e->trk_head_index[c] +
                       (head.reversed ? -head.rate : head.rate), len);
  const int32_t turn = le_turn_begin(e, t, len);
  t->prev_head.origin = le_head_origin(&t->prev_head, index, pos, len);
  if (!le_head_is_identity(&head)) le_track_disengage_prints(t);
  le_span_log(e, t, frame, t->log_play_len, le_head_index(&head, pos, len),
              turn);
}

static void le_clock_play(le_engine* e, int32_t c, uint64_t frame) {
  le_track* t = &e->tracks[c];
  store_i32(&t->a_state, LE_TRACK_PLAYING);
  le_track_gate_mutes(t);
  le_plog_push(e, frame, (le_command){.code = LE_CMD_PLAY, .arg_i = c});
  if (e->trk_play_gain[c] > 0.0f) le_clock_fade_move(e, c, frame);
}

/* A defining take that begins `p` frames after its downbeat: its loop starts
 * on the downbeat, silent until its first frame. What comes in was played to
 * what went out a round trip ago, so it is written that much earlier, as a
 * later take is (a_record_offset). */
static void le_clock_take_from_top(le_engine* e, le_track* t, int32_t p) {
  p -= load_i32(&e->a_record_offset);
  const int32_t ch = (int32_t)(t - e->tracks);
  if (p <= 0 || p >= e->sample_rate || p >= e->max_loop_frames) return;
  for (int32_t l = 0; l < le_lanes_active(t); ++l) {
    const int32_t live = load_i32(&t->lanes[l].a_live);
    if (t->lanes[l].pool[live] == NULL || t->lanes[l].pool_cap[live] < p) {
      continue;
    }
    memset(t->lanes[l].pool[live], 0, (size_t)p * sizeof(float));
    const le_heard* h = &e->heard[ch][l];
    for (int k = 0; k < LE_HEARD_PLANES; ++k) {
      float* plane = le_heard_plane(h, k, live);
      if (plane != NULL && h->cap[live] >= p) {
        memset(plane, 0, (size_t)p * sizeof(float));
      }
    }
  }
  t->record_pos = p;
  t->record_start = p;
}

/* Defining takes begun `p` frames after a downbeat start on it, and so do the
 * click's beats. */
static void le_clock_takes_place(le_engine* e, int64_t p) {
  if (e->clock.length > 0) return;
  const int32_t at = (int32_t)(p < INT32_MAX ? p : INT32_MAX);
  e->click_free_running = 0; /* the click's beats are the clock's */
  e->click_free_lead = at;
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    if (load_i32(&t->a_state) == LE_TRACK_RECORDING) {
      e->clock_takes |= 1u << c;
      le_clock_take_from_top(e, t, at);
    }
  }
}

/* Start: every recorded track plays from the top, `p` frames in, and what was
 * waiting to record begins there too. Returns the tracks that play. */
static uint32_t le_clock_start_now(le_engine* e, int64_t p, uint64_t frame) {
  const int32_t mode = load_i32(&e->a_looper_mode);
  const int sections =
      mode == LE_LOOPER_MODE_SONG || mode == LE_LOOPER_MODE_BAND;
  const int32_t primary = le_handoff_primary(e);
  const int32_t section = sections ? le_clock_start_section(e) : -1;
  le_song_cancel(e); /* a waiting Record keeps its arm, fired below */
  uint32_t play = 0u;
  /* A Stop cancels a count-in; these stops do not. */
  const int32_t counting = e->count_in_total;
  e->count_in_total = 0;
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    const int playing = load_i32(&t->a_state) == LE_TRACK_PLAYING;
    if (sections && c != section && c != primary) {
      if (playing) {
        le_plog_push(e, frame, (le_command){.code = LE_CMD_STOP, .arg_i = c});
        handle_stop(e, c, frame);
      }
      continue;
    }
    if (le_clock_playable(e, t)) play |= 1u << c;
  }
  e->count_in_total = counting;
  le_clock_place(e, p, play);
  for (int32_t c = 0; c < e->track_count; ++c) {
    if (!(play & (1u << c))) continue;
    if (load_i32(&e->tracks[c].a_state) == LE_TRACK_PLAYING) {
      le_clock_fade_move(e, c, frame);
    } else {
      le_clock_play(e, c, frame);
    }
  }
  if (e->clock.length > 0) {
    /* The downbeat's click sounds unless it is a beat late already. */
    if (e->grid_total_beats > 0 &&
        p * e->grid_total_beats < (int64_t)e->clock.length) {
      e->grid_prev_beat = -1;
    } else {
      le_grid_beat_settle(e);
    }
  }
  le_clock_transport_log(e, 0xFA, play, frame);
  /* The external clock is the count-in: its takes begin here. */
  if (e->count_in_total > 0) le_count_in_commit(e, frame);
  /* One track records at a time: the last armed, unless the count-in began
   * one. The others wait no more: each would end the take before it as that
   * begins. */
  int recording = 0;
  for (int32_t c = 0; c < e->track_count; ++c) {
    const int32_t st = load_i32(&e->tracks[c].a_state);
    recording |= st == LE_TRACK_RECORDING || st == LE_TRACK_OVERDUBBING;
  }
  const int32_t arm = recording ? -1 : le_clock_newest_arm(e, -1);
  for (int32_t c = 0; c < e->track_count; ++c) {
    if (c != arm && e->tracks[c].pending_record) le_handoff_disarm(e, c);
  }
  if (arm >= 0) le_clock_arm_begin(e, arm, frame);
  le_clock_takes_place(e, p);
  return play;
}

/* Continue: the tracks the Stop stopped play on from the place it kept, `p`
 * frames in. Returns 0 when there is none: a running rig plays on. */
static uint32_t le_clock_continue_now(le_engine* e, int64_t p,
                                      uint64_t frame) {
  const uint32_t mask = e->clock_resume;
  if (mask == 0u) return 0u;
  const int shared = e->clock.length > 0;
  for (int32_t c = 0; shared && c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    /* Back on the clock, at its own speed, as a local Play puts it. */
    if ((mask & (1u << c)) && le_track_detached(e, t)) le_track_park_head(e, t);
  }
  if (shared) {
    le_clock_run_on(&e->clock, &e->loop_iteration, p);
    store_i32(&e->a_master_pos, e->clock.position);
    le_grid_beat_settle(e);
  }
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    if (!(mask & (1u << c)) || load_i32(&t->a_state) != LE_TRACK_STOPPED) {
      continue;
    }
    if (!shared) le_clock_run_on(&t->free_clock, &t->free_iteration, p);
    t->sounding_frames += (double)p * t->head.rate;
    le_clock_play(e, c, frame);
  }
  le_clock_transport_log(e, 0xFB, mask, frame);
  return mask;
}

/* Whether a Start or Continue is about to begin a defining take. */
static int le_clock_take_waits(le_engine* e) {
  if (e->clock.length > 0) return 0;
  if (e->clock_launch == 0xFB) return le_clock_newest_arm(e, LE_ARM_CLOCK) >= 0;
  if (e->count_in_total > 0) return 1;
  for (int32_t c = 0; c < e->track_count; ++c) {
    if (e->tracks[c].pending_record) return 1;
  }
  return 0;
}

/* The loops are where they belong `since` frames after the downbeat, and stay
 * with it, whatever they were anchored to. */
static void le_clock_anchor_bar(le_engine* e, double since) {
  const double ppf = le_clock_pulses_per_frame(e);
  if (e->clock.length <= 0 || !(ppf > 0.0)) return;
  le_clock_lock_drop(e);
  le_clock_lock_anchor(e, (double)e->clock_bar_k + since * ppf, 0.0);
}

/* A first take a Start began has closed: its loop began when the take's last
 * frames were in (the seam's, the round trip's), so it goes to where the
 * master is, as if it had played since the Start. `since`: frames of the song
 * since the downbeat. */
static void le_clock_takes_settle(le_engine* e, double since, uint64_t frame) {
  for (int32_t c = 0; c < e->track_count; ++c) {
    le_track* t = &e->tracks[c];
    if (!(e->clock_takes & (1u << c))) continue;
    const int32_t st = load_i32(&t->a_state);
    if (st == LE_TRACK_RECORDING) continue;
    /* Another track recorded or recording is in time with this loop as it
     * plays: then neither moves. */
    int others = 0;
    for (int32_t o = 0; e->clock.length > 0 && o < e->track_count; ++o) {
      others |= o != c && load_i32(&e->tracks[o].a_state) != LE_TRACK_EMPTY;
    }
    if (st == LE_TRACK_PLAYING && !others && !le_clock_captures_closed(e)) {
      continue;
    }
    e->clock_takes &= ~(1u << c);
    if (st != LE_TRACK_PLAYING || others) continue; /* or stopped, or dubbed */
    le_clock_place(e, le_clock_song_place(
                          e, since + (double)e->output_latency_frames),
                   1u << c);
    le_clock_fade_move(e, c, frame);
    if (e->clock.length > 0) le_grid_beat_settle(e);
    le_clock_transport_log(e, 0xFA, 1u << c, frame);
    le_clock_anchor_bar(e, since);
  }
}

/* Once a block, after the drain, with the block's filtered start time: keeps
 * the downbeat's place in the pulse count, and starts what a Start or
 * Continue is waiting to start. */
static void le_clock_transport_step(le_engine* e, double t_ns,
                                    uint64_t frame) {
  le_clock_follow* f = &e->clock_follow;
  e->click_free_lead = 0; /* for the launch's own block only */
  if (e->clock_resume != 0u) {
    /* A track emptied while stopped is not resumed; anything that plays by
     * another way ends the hold. */
    uint32_t mask = e->clock_resume;
    int runs = 0;
    for (int32_t c = 0; c < e->track_count; ++c) {
      const int32_t st = load_i32(&e->tracks[c].a_state);
      if (st == LE_TRACK_EMPTY) mask &= ~(1u << c);
      runs |= st == LE_TRACK_PLAYING || st == LE_TRACK_OVERDUBBING;
    }
    if (runs || mask == 0u) {
      le_clock_hold_release(e, frame);
    } else if (mask != e->clock_resume) {
      le_clock_set_resume(e, mask);
    }
  }

  double k = 0.0;
  const int ready = t_ns > 0.0 &&
                    le_clock_follow_phase_at(f, (uint64_t)t_ns, &k);
  if (f->mark != 0u) {
    /* The follower may find that it missed pulses before the downbeat, or
     * that it had not. Then the downbeat's index moves, and the anchor. */
    const int64_t bar = (int64_t)f->mark - 1;
    if (e->lock_on) e->lock_k += (double)(bar - e->clock_bar_k);
    e->clock_bar_k = bar;
    if (f->state != LE_CLOCK_FOLLOW_SYNCED &&
        e->clock_now_ns > f->last_t + LE_CLOCK_BACKLOG_NS) {
      f->mark = 0u;
    }
  }
  if (e->clock_wait && e->clock_launch == 0 &&
      (e->clock_action == 0 ||
       e->clock_now_ns > e->clock_wait_ns + LE_CLOCK_BACKLOG_NS)) {
    le_clock_wait_end(e, frame);
  }
  const double ppf = le_clock_pulses_per_frame(e);
  if (e->clock_hold_k >= 0 && e->clock_resume != 0u) {
    /* The Stop came in this block's drain. The master stopped between two
     * pulses, and goes on with the second. */
    double now = (double)f->pulses - 1.0;
    if (ready) {
      now = k;
    } else if (f->have_last) {
      now += fmin((t_ns - (double)f->last_t) * 1e-9 * e->sample_rate * ppf, 1.0);
    }
    e->clock_hold_lead =
        ppf > 0.0 ? ((double)e->clock_hold_k - now) / ppf : 0.0;
  }
  e->clock_hold_k = -1;
  if (e->clock_takes != 0u) {
    if (f->mark == 0u) {
      e->clock_takes = 0u; /* the count since the Start is lost */
    } else if (ready && ppf > 0.0 && e->clock_launch == 0) {
      le_clock_takes_settle(e, (k - (double)e->clock_bar_k) / ppf, frame);
    }
  }
  if (!e->clock_follow_transport && f->state == LE_CLOCK_FOLLOW_SYNCED) {
    const int32_t arm = le_clock_newest_arm(e, LE_ARM_CLOCK);
    if (arm >= 0) le_clock_arm_fire(e, arm, frame);
  }
  if (e->clock_launch == 0) return;

  le_clock_close_captures(e, frame); /* one begun since, too */
  if (!le_clock_captures_closed(e)) return;
  const double arrived =
      (t_ns - (double)e->clock_bar_ns) * 1e-9 * (double)e->sample_rate;
  double since = arrived;
  if (ready && ppf > 0.0) {
    /* By the follower's line, which a pulse's jitter does not move. Whole
     * pulses between the two are ones missed just before the downbeat, which
     * the follower counts only once the next has come. */
    const double pulses = k - (double)e->clock_bar_k;
    const double missed = pulses - arrived * ppf;
    const double whole = floor(missed + 0.5);
    since = (pulses - (fabs(missed - whole) < 0.25 ? whole : 0.0)) / ppf;
  }
  const int32_t action = e->clock_launch;
  const double lead = action == 0xFA ? (double)e->output_latency_frames
                                     : e->clock_hold_lead;
  int64_t p = llround(since + lead);
  if (p < 0) p = 0;
  /* What comes in now was played before the loop's top: not yet. */
  const int64_t top = llround(since + (double)e->output_latency_frames);
  if (le_clock_take_waits(e) && top < load_i32(&e->a_record_offset)) return;
  e->clock_launch = 0;
  e->clock_takes = 0u;
  const uint32_t started = action == 0xFA ? le_clock_start_now(e, p, frame)
                                          : le_clock_continue_now(e, p, frame);
  le_clock_set_resume(e, 0u);
  const int32_t arm = le_clock_newest_arm(e, LE_ARM_CLOCK);
  if (arm >= 0) { /* a Continue: a Start leaves none */
    le_clock_arm_fire(e, arm, frame);
    if (load_i32(&e->tracks[arm].a_state) == LE_TRACK_RECORDING) {
      le_clock_takes_place(e, top);
    }
  }
  le_clock_wait_end(e, frame);
  if (started != 0u) le_clock_anchor_bar(e, (double)p - lead);
}
