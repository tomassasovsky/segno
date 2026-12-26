import 'package:companion/words/words.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:songs_repository/songs_repository.dart';

const List<SongPart> _parts = [
  SongPart(name: 'Intro', bars: 2),
  SongPart(name: 'Verse', bars: 8, words: 'one\n\ntwo\nthree\nfour'),
  SongPart(name: 'Outro', bars: 4, words: 'five'),
];

/// Of a bar, in µs.
const int _bar = 1000000;

void main() {
  group(WordsFollower, () {
    late WordsFollower words;
    late ({String boot, int revision}) epoch;

    setUp(() {
      words = WordsFollower(_parts);
      epoch = (boot: 'a', revision: 1);
    });

    /// The console says at [now], in bars of the clock, that the loop of [bars]
    /// bars is [passed] bars in.
    void hear(
      double passed, {
      required num now,
      int bars = 4,
      num bar = 1,
      bool running = true,
    }) => words.follow(
      LoopAnchor(
        at: (now * _bar).round(),
        position: passed / bars,
        lapMicros: (bars * bar * _bar).round(),
        running: running,
      ),
      bars: bars,
      epoch: epoch,
      now: (now * _bar).round(),
    );

    WordsPlace at(num now) => words.placeAt((now * _bar).round());

    void start(num now, {int part = 0}) =>
        words.start(part, now: (now * _bar).round());

    group('with the loops', () {
      test('goes from part to part and from line to line over many rounds', () {
        hear(0, now: 0);
        start(0);

        expect([at(1.9).part, at(1.9).barsLeft], [0, 1]);
        expect([at(2).part, at(2).line, at(2).barsLeft], [1, 0, 8]);
        expect([at(4.5).part, at(4.5).line, at(4.5).barsLeft], [1, 1, 6]);
        expect([at(9.9).part, at(9.9).line, at(9.9).barsLeft], [1, 3, 1]);
        expect([at(10).part, at(10).barsLeft], [2, 4]);
      });

      test('ends after the last part, back at the first one', () {
        hear(0, now: 0);
        start(0);

        expect(at(13.9).isOn, isTrue);
        expect(at(14), const WordsPlace(barsLeft: 2));
      });

      test('says how much of the part has passed', () {
        hear(0, now: 0);
        start(0);

        final place = at(3);
        expect(place.progressAt(4 * _bar), .25);
        expect(place.progressAt(20 * _bar), 1);
      });

      test('starts at the next bar line when the loops run', () {
        hear(1.5, now: 0);
        start(0, part: 1);

        expect([at(.4).line, at(.4).barsLeft], [0, 8]);
        expect(at(.4).progressAt((.4 * _bar).round()), 0);
        expect(at(2.6).line, 1);
      });

      test('starts at a bar line that has just passed', () {
        hear(1.02, now: 0);
        start(0, part: 1);

        expect(at(1).barsLeft, 7);
      });

      for (final (name, bars, barMicros) in const [
        ('3/4', 4, 1.5),
        ('7/8', 3, 1.75),
      ]) {
        test('counts the bars of $name, however long they are', () {
          hear(0, now: 0, bars: bars, bar: barMicros);
          start(0);

          expect(at(1.99 * barMicros).part, 0);
          expect(at(2.01 * barMicros).part, 1);
          expect(at(6.01 * barMicros).line, 2);
          expect(at(10.01 * barMicros).part, 2);
        });
      }
    });

    group('from one anchor to the next', () {
      test('keeps the rounds that passed, and takes over the fine place', () {
        hear(0, now: 0);
        start(0);
        // Bar 9 is the second of the third round, and the console is a little
        // ahead of the count.
        hear(1.03, now: 9);

        expect([at(9).part, at(9).barsLeft], [1, 1]);
        expect(at(9.98).part, 2);
      });

      test('does not go back when an anchor over the end of a round is early '
          'or late', () {
        hear(0, now: 0);
        start(0);

        hear(3.99, now: 8.01);
        expect(at(8.01).barsLeft, 3);
        hear(.01, now: 8.02);
        expect(at(8.02).barsLeft, 2);
      });

      test('survives a pause of the link of many rounds', () {
        hear(0, now: 0);
        start(0);
        at(2);
        hear(3, now: 11);

        expect([at(11).part, at(11).barsLeft], [2, 3]);
      });

      test('goes on at the same bar in another tempo', () {
        hear(0, now: 0);
        start(0);
        // At bar 5 the bars become shorter.
        hear(1, now: 5, bar: .8);

        expect(at(5).barsLeft, 5);
        expect(at(9.01).part, 2);
      });

      test('goes on at the same bar when the loop becomes longer, whichever of '
          'its two messages comes first', () {
        for (final (halfway, bars) in const [(8, 4), (4, 8)]) {
          words = WordsFollower(_parts);
          hear(0, now: 0);
          start(0);

          // Twice the time and as many bars, or the other way round.
          words.follow(
            LoopAnchor(
              at: 5 * _bar,
              position: halfway == 8 ? 5 / 8 : 1 / 4,
              lapMicros: halfway * _bar,
            ),
            bars: bars,
            epoch: epoch,
            now: 5 * _bar,
          );
          expect(at(5).barsLeft, 5);
          hear(5.03, now: 5.03, bars: 8);

          expect(at(5.03).barsLeft, 5);
          expect([at(9.99).part, at(10).part], [1, 2]);
        }
      });

      test('believes in much longer bars after a while', () {
        hear(0, now: 0);
        start(0);
        hear(1, now: 5, bar: 2);
        hear(1.3, now: 5.6, bar: 2);

        // The fifth bar began at 5, and ends two later.
        expect(at(6.9).barsLeft, 5);
        expect(at(7.1).barsLeft, 4);
      });
    });

    group('while the loops stand still', () {
      setUp(() {
        hear(0, now: 0);
        start(0);
        hear(0, now: 5.5, running: false);
      });

      test('waits at the start of the part', () {
        expect(at(30), const WordsPlace(part: 1, isOn: true, barsLeft: 8));
        expect(words.changesAfter(30 * _bar), isNull);
      });

      test('waits where the loops stopped, also when it hears of it late', () {
        hear(0, now: 0);
        start(0);
        words.follow(
          const LoopAnchor(
            at: 5 * _bar,
            position: 0,
            lapMicros: 4 * _bar,
            running: false,
          ),
          bars: 4,
          epoch: epoch,
          now: 60 * _bar,
        );

        expect([at(60).isOn, at(60).part], [true, 1]);
      });

      test('begins the part again with the loops', () {
        // The console looks a moment after the start.
        hear(.02, now: 30);

        expect(at(30.5).barsLeft, 8);
        expect(at(37.9).part, 1);
        expect(at(38).part, 2);
      });

      test('begins the part at the next bar line when the news is old', () {
        hear(.02, now: 30);
        words
          ..follow(null, bars: 0, epoch: epoch, now: 31 * _bar)
          ..follow(
            const LoopAnchor(at: 30 * _bar, position: 0, lapMicros: 4 * _bar),
            bars: 4,
            epoch: epoch,
            now: (36.5 * _bar).round(),
          );

        expect([at(36.5).part, at(36.5).barsLeft], [1, 8]);
        expect(at(38.1).barsLeft, 7);
      });

      test('goes to a part at once', () {
        words.goTo(2, now: 30 * _bar);

        expect(at(30).part, 2);
      });

      test('takes the part that was waited for', () {
        hear(0, now: 30);
        words.goTo(2, now: (30.5 * _bar).round());
        hear(0, now: 30.6, running: false);

        expect(at(30.6), const WordsPlace(part: 2, isOn: true, barsLeft: 4));
      });
    });

    test('follows nothing without bars', () {
      hear(0, now: 0);
      start(0, part: 1);
      words.follow(
        const LoopAnchor(at: 0, position: 0, lapMicros: _bar),
        bars: 0,
        epoch: epoch,
        now: 3 * _bar,
      );

      expect(words.isCounting, isFalse);
      expect(at(100).part, 1);
    });

    for (final (what, other) in const [
      ('session', (boot: 'a', revision: 2)),
      ('start of the console', (boot: 'b', revision: 1)),
    ]) {
      test('starts over with another $what', () {
        hear(0, now: 0);
        start(0);
        expect(at(5).part, 1);
        epoch = other;
        hear(0, now: 5);

        expect(at(5), const WordsPlace(barsLeft: 2));
      });
    }

    test(
      'does not start over when it hears first what the loops belong to',
      () {
        words
          ..follow(null, bars: 0, epoch: null, now: 0)
          ..start(1, now: 0);
        hear(0, now: 1);

        expect([at(1).isOn, at(1).part], [true, 1]);
      },
    );

    group('goTo', () {
      setUp(() {
        hear(0, now: 0);
        start(0);
      });

      test('waits for the bar line', () {
        words.goTo(2, now: (4.5 * _bar).round());

        expect([at(4.5).part, at(4.5).goingTo, at(4.5).barsLeft], [1, 2, 1]);
        expect([at(5).part, at(5).goingTo, at(5).barsLeft], [2, null, 4]);
      });

      test('takes the bar line after one that is too close', () {
        words.goTo(2, now: (4.98 * _bar).round());

        expect(at(5.5).part, 1);
        expect(at(6).part, 2);
      });

      test('ends a stay', () {
        words
          ..stay(on: true, now: 3 * _bar)
          ..goTo(0, now: 3 * _bar);

        expect(at(3).isStaying, isFalse);
        expect(at(4).part, 0);
      });
    });

    test('stays on a part until it goes on after the round it is in', () {
      hear(0, now: 0);
      start(0);
      words.stay(on: true, now: 1 * _bar);

      expect([at(7.5).part, at(7.5).barsLeft], [0, 1]);
      words.stay(on: false, now: (7.5 * _bar).round());
      expect(at(8).part, 1);
    });

    group('rewrite', () {
      test('keeps the part, or takes the last one that is left', () {
        hear(0, now: 0);
        start(0, part: 2);
        words.rewrite(_parts.take(2).toList());

        expect(at(1).part, 1);
      });

      test('forgets the way to a part that is gone', () {
        hear(0, now: 0);
        start(0);
        words
          ..goTo(2, now: _bar ~/ 2)
          ..rewrite(_parts.take(2).toList());

        expect(at(.5).goingTo, isNull);
        expect(at(1.5).part, 0);
      });
    });

    test('says when something changes: a line, a bar, a part', () {
      hear(0, now: 0);
      start(0, part: 1);
      words.rewrite(const [
        SongPart(name: 'Intro', bars: 2),
        SongPart(name: 'Verse', bars: 3, words: 'one\ntwo'),
      ]);

      expect(words.changesAfter(0), 1 * _bar + 1);
      expect(words.changesAfter(1 * _bar + 1), (1.5 * _bar).round() + 1);
      expect(words.changesAfter((1.5 * _bar).round() + 1), 2 * _bar + 1);
    });
  });
}
