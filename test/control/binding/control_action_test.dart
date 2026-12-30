import 'package:flutter_test/flutter_test.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/looper/model/interaction_mode.dart';

/// The shared vocabulary three assignment surfaces draw from: its keys are
/// identity, so every one of them has to survive a round trip unchanged, and
/// a key this build cannot honour has to decode to nothing rather than to
/// something nearby.
void main() {
  group('ControlAction keys', () {
    test('every catalogue entry round-trips through its own key', () {
      for (final action in controlActionCatalogue()) {
        expect(ControlAction.tryParse(action.key), action, reason: action.key);
      }
    });

    test('the catalogue has no two entries under one key', () {
      final keys = [for (final a in controlActionCatalogue()) a.key];
      expect(keys.toSet(), hasLength(keys.length));
    });

    test('the accepted spellings are the ones stored', () {
      expect(const ModeAction(InteractionMode.record).key, 'mode:tracks');
      expect(const ModeAction(InteractionMode.mute).key, 'mode:mute');
      expect(const ModeAction(InteractionMode.reverse).key, 'mode:reverse');
      expect(
        const CommandAction(ControlCommand.recordPlay).key,
        'command:record-play',
      );
      // The bank is NOT under `command:` — the accepted catalogue spells it
      // this way, and a shared vocabulary has to match it exactly.
      expect(const CommandAction(ControlCommand.nextBank).key, 'bank:next');
      expect(
        ControlAction.tryParse('command:tap-tempo'),
        const CommandAction(ControlCommand.tapTempo),
      );
      expect(
        ControlAction.tryParse('command:track-fx-off'),
        const CommandAction(ControlCommand.trackFxOff),
      );
      expect(
        ControlAction.tryParse('command:track-fx-on'),
        const CommandAction(ControlCommand.trackFxOn),
      );
      expect(const TrackPedalAction(2).key, 'track:2');
      expect(const SelectTrackAction(2).key, 'select-track:2');
      expect(
        const TrackOperationAction(
          operation: TrackOperation.mute,
          scope: SelectedTrackScope(),
        ).key,
        'direct:mute:selected',
      );
      expect(
        const TrackOperationAction(
          operation: TrackOperation.clear,
          scope: FixedTrackScope(5),
        ).key,
        'direct:clear:5',
      );
      expect(
        ControlAction.tryParse('direct:reverse:all'),
        const TrackOperationAction(
          operation: TrackOperation.reverse,
          scope: AllTracksScope(),
        ),
      );
    });

    test('a key this build cannot honour decodes to nothing', () {
      for (final key in [
        '',
        'mode',
        'mode:unknown',
        'mode:mute:extra',
        'track:8',
        'track:-1',
        'track:x',
        'track:03',
        'select-track:99',
        'select-track:+2',
        'direct:mute',
        'direct:speed:selected',
        'direct:mute:9',
        'direct:mute:03',
        'command:teleport',
        'bank:previous',
      ]) {
        expect(ControlAction.tryParse(key), isNull, reason: key);
      }
    });

    test('clear-all is refused as a per-track operation — Clear All is ONE '
        'grouped edit, and eight clears behind one stomp would leave eight '
        'undo steps', () {
      expect(ControlAction.tryParse('direct:clear:all'), isNull);
      expect(
        controlActionCatalogue().where(
          (a) =>
              a is TrackOperationAction &&
              a.operation == TrackOperation.clear &&
              a.scope is AllTracksScope,
        ),
        isEmpty,
      );
    });
  });

  group('the catalogue', () {
    test('lists a fixed-track entry per channel and per operation', () {
      final fixed = controlActionsIn(ControlActionGroup.fixed);
      expect(fixed, hasLength(8 * TrackOperation.values.length));
    });

    test('groups every entry, and offers only the groups that have one', () {
      final groups = controlActionGroups();
      for (final action in controlActionCatalogue()) {
        expect(groups, contains(action.group), reason: action.key);
      }
      // The headings a later part fills are declared but not offered yet — a
      // picker tab with nothing under it is a promise the rig cannot keep.
      expect(groups, isNot(contains(ControlActionGroup.loopModes)));
      // The FX group holds the former FX-mode Stop sweeps (#1229).
      expect(controlActionsIn(ControlActionGroup.fx), const [
        CommandAction(ControlCommand.trackFxOff),
        CommandAction(ControlCommand.trackFxOn),
      ]);
      // The backing's commands (SEG-60); the face itself is a mode.
      expect(
        [
          for (final action in controlActionsIn(ControlActionGroup.backing))
            action.key,
        ],
        [
          'backing:play',
          'backing:stop',
          'backing:previous',
          'backing:next',
          'backing:rewind',
          'backing:forward',
          'backing:end',
        ],
      );
      const backing = ModeAction(InteractionMode.backing);
      expect(ControlAction.tryParse('mode:backing'), backing);
      expect(backing.group, ControlActionGroup.functions);
      // The Sessions group holds the two session commands (#1229, #1910).
      expect(controlActionsIn(ControlActionGroup.sessions), const [
        CommandAction(ControlCommand.newLoop),
        CommandAction(ControlCommand.saveSession),
      ]);
    });

    test('the songs of a set are a group of their own (SEG-309)', () {
      expect(controlActionsIn(ControlActionGroup.setlist), const [
        CommandAction(ControlCommand.songNext),
        CommandAction(ControlCommand.songPrevious),
      ]);
      expect(
        ControlAction.tryParse('song:next'),
        const CommandAction(ControlCommand.songNext),
      );
      expect(
        ControlAction.tryParse('song:previous'),
        const CommandAction(ControlCommand.songPrevious),
      );
    });

    test('the Sessions face is a mode a control can be assigned (#1910)', () {
      const sessions = ModeAction(InteractionMode.sessions);
      expect(sessions.key, 'mode:sessions');
      expect(ControlAction.tryParse('mode:sessions'), sessions);
      expect(sessions.group, ControlActionGroup.functions);
      expect(controlActionCatalogue(), contains(sessions));
    });

    test('the session commands keep the keys of the accepted catalogue', () {
      expect(
        const CommandAction(ControlCommand.newLoop).key,
        'command:new-loop',
      );
      expect(
        const CommandAction(ControlCommand.saveSession).key,
        'session:save',
      );
      expect(
        ControlAction.tryParse('command:new-loop'),
        const CommandAction(ControlCommand.newLoop),
      );
      expect(
        ControlAction.tryParse('session:save'),
        const CommandAction(ControlCommand.saveSession),
      );
      // Previous and next were dropped for the Sessions face (#1910).
      expect(ControlAction.tryParse('session:next'), isNull);
      expect(ControlAction.tryParse('session:previous'), isNull);
    });

    test('every group listing is a subset of the catalogue, in its order', () {
      final catalogue = controlActionCatalogue();
      for (final group in controlActionGroups()) {
        final listed = controlActionsIn(group);
        expect(listed, isNotEmpty);
        expect(listed, catalogue.where((a) => a.group == group).toList());
      }
    });
  });

  group('ActionScope', () {
    test('round-trips its tokens', () {
      for (final scope in [
        const SelectedTrackScope(),
        const AllTracksScope(),
        const FixedTrackScope(0),
        const FixedTrackScope(7),
      ]) {
        expect(ActionScope.tryParse(scope.token), scope);
      }
    });

    test('refuses a channel the rig does not have', () {
      expect(ActionScope.tryParse('8'), isNull);
      expect(ActionScope.tryParse('-1'), isNull);
      expect(ActionScope.tryParse('everything'), isNull);
    });
  });

  group('instrument actions', () {
    test('round-trip through their stored keys', () {
      final offered = instrumentActions({
        '1f-0': [60],
        '1f-1': [48, 55, 64],
      });
      expect(offered.map((action) => action.key), [
        for (final (id, notes) in [('1f-0', '60'), ('1f-1', '48,55,64')]) ...[
          'instrument:$id:notes:$notes:held',
          'instrument:$id:notes:$notes:latch',
          'instrument:$id:sustain:held',
          'instrument:$id:sustain:latch',
        ],
      ]);
      for (final action in offered) {
        expect(ControlAction.tryParse(action.key), action, reason: action.key);
        expect(action.group, ControlActionGroup.instruments);
      }
      expect(instrumentActions(const {}), isEmpty);
    });

    test('a malformed key names nothing', () {
      for (final key in [
        'instrument',
        'instrument:a',
        'instrument::sustain:held',
        'instrument:a:sustain:forever',
        'instrument:a:sustain:60:held',
        'instrument:a:vibrato:held',
        'instrument:a:notes:held',
        'instrument:a:notes::held',
        'instrument:a:notes:sixty:held',
        'instrument:a:notes:060:held',
        'instrument:a:notes:128:held',
        'instrument:a:notes:-1:held',
        'instrument:a:notes:64,60:held',
        'instrument:a:notes:60,60:held',
        'instrument:a:notes:${List.generate(40, (i) => i).join(',')}:held',
      ]) {
        expect(ControlAction.tryParse(key), isNull, reason: key);
      }
    });

    test('only While held needs a press and a release', () {
      const held = InstrumentSustainAction(
        instrument: 'a',
        hold: InstrumentHold.held,
      );
      const latch = InstrumentSustainAction(
        instrument: 'a',
        hold: InstrumentHold.latch,
      );
      expect(soundsWhileHeld(held), isTrue);
      expect(soundsWhileHeld(latch), isFalse);
      expect(
        soundsWhileHeld(const CommandAction(ControlCommand.stop)),
        isFalse,
      );
      expect(soundsWhileHeld(null), isFalse);
    });
  });
}
