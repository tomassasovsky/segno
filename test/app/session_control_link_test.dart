import 'package:flutter_test/flutter_test.dart';
import 'package:segno/app/session_control_link.dart';

void main() {
  late SessionControlLink link;
  late List<String> heard;

  setUp(() {
    link = SessionControlLink();
    heard = [];
  });

  test('sends nothing anywhere without a follower', () {
    expect(link.inForce, isEmpty);
    link
      ..loadBindings('remap')
      ..releaseHeld()
      ..newLoop()
      ..save()
      ..open('a')
      ..refreshSessions();
  });

  test('the control follows a loaded set and a release, in the send', () {
    link
      ..followControl(
        bindings: (encoded) => heard.add('bindings $encoded'),
        release: () => heard.add('release'),
      )
      ..releaseHeld()
      ..loadBindings('remap');
    expect(heard, ['release', 'bindings remap']);
    link
      ..unfollowControl()
      ..loadBindings('other');
    expect(heard, hasLength(2));
  });

  test('the session follows each command, in the send', () {
    link
      ..followSession(
        newLoop: () => heard.add('new'),
        save: () => heard.add('save'),
        open: (id) => heard.add('open $id'),
        refresh: () => heard.add('refresh'),
      )
      ..newLoop()
      ..save()
      ..open('a')
      ..refreshSessions();
    expect(heard, ['new', 'save', 'open a', 'refresh']);
    link
      ..unfollowSession()
      ..save();
    expect(heard, hasLength(4));
  });
}
