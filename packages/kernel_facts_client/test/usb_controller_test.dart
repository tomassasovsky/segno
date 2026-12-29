import 'dart:io';

import 'package:kernel_facts_client/kernel_facts_client.dart';
import 'package:test/test.dart';

void main() {
  group('soundCardSharesTouchController', () {
    const pcie = 'devices/platform/axi/1000120000.pcie';
    // The paths the console's kernel gives its two controllers.
    const a = '$pcie/1f00300000.usb/xhci-hcd.1/usb3';
    const b = '$pcie/1f00200000.usb/xhci-hcd.0/usb1';

    late Directory sys;

    setUp(() => sys = Directory.systemTemp.createTempSync('sysfs-test'));
    tearDown(() => sys.deleteSync(recursive: true));

    /// Lists the device at [path] as [name] in /sys/class/[kind].
    void link(String kind, String name, String path) {
      Directory('${sys.path}/$path').createSync(recursive: true);
      Directory('${sys.path}/class/$kind').createSync(recursive: true);
      Link('${sys.path}/class/$kind/$name').createSync('${sys.path}/$path');
    }

    void card(int index, String device) {
      final path = '$device/sound/card$index';
      link('sound', 'card$index', path);
      Link('${sys.path}/$path/device').createSync('${sys.path}/$device');
    }

    void input(int index, String device, {String properties = '2'}) {
      final path = '$device/input/input$index';
      link('input', 'input$index', path);
      File('${sys.path}/$path/properties').writeAsStringSync('$properties\n');
      // Listed beside it, with no properties of its own.
      link('input', 'event$index', '$path/event$index');
    }

    void touchScreens(String hub) {
      input(3, '$hub/1-2/1-2.2/1-2.2.2/1-2.2.2:1.0/0003:0001:0001.0001');
      input(4, '$hub/1-2/1-2.3/1-2.3:1.0/0003:0002:0002.0002');
    }

    bool shares({int card = 2}) =>
        soundCardSharesTouchController(card, sysfs: sys.path);

    test('is false on the port with a controller of its own', () {
      card(2, '$a/3-1/3-1:1.0');
      touchScreens(b);
      expect(shares(), isFalse);
    });

    test('is true through the hub the touch screens are on', () {
      card(2, '$b/1-2/1-2.1/1-2.1:1.0');
      touchScreens(b);
      expect(shares(), isTrue);
    });

    test("is true at USB 3 speed, on the controller's other root hub", () {
      card(2, '${b.replaceFirst('usb1', 'usb2')}/2-2/2-2.1/2-2.1:1.0');
      touchScreens(b);
      expect(shares(), isTrue);
    });

    test('follows the arrangement when a boot numbers the controllers the '
        'other way around', () {
      const swappedA = '$pcie/1f00300000.usb/xhci-hcd.0/usb1';
      const swappedB = '$pcie/1f00200000.usb/xhci-hcd.1/usb3';
      card(1, '$swappedA/1-1/1-1:1.0');
      card(2, '$swappedB/3-2/3-2.1/3-2.1:1.0');
      touchScreens(swappedB);
      expect(shares(card: 1), isFalse);
      expect(shares(), isTrue);
    });

    test('is false for an interface with a hub inside, on its own '
        'controller', () {
      card(2, '$a/3-1/3-1.4/3-1.4:1.0');
      touchScreens(b);
      expect(shares(), isFalse);
    });

    test('is false beside a keyboard or a pedal, which are not touch '
        'screens', () {
      card(2, '$a/3-1/3-1.4/3-1.4:1.0');
      input(5, '$a/3-1/3-1.2/3-1.2:1.0/0003:0003:0003.0003', properties: '0');
      expect(shares(), isFalse);
    });

    test('reads the lowest word of the properties, which comes last', () {
      card(2, '$b/1-2/1-2.1/1-2.1:1.0');
      input(3, '$b/1-2/1-2.3/1-2.3:1.0/0003:01', properties: '2 0');
      expect(shares(), isFalse);
      input(4, '$b/1-2/1-2.2/1-2.2:1.0/0003:02', properties: '0 2');
      expect(shares(), isTrue);
    });

    test('is false for an HDMI card', () {
      card(2, 'devices/platform/axi/axi:gpu/107c701400.hdmi');
      touchScreens(b);
      expect(shares(), isFalse);
    });

    test('is false with no such card', () {
      touchScreens(b);
      expect(shares(), isFalse);
    });

    test('is false when the touch screens cannot be read', () {
      card(2, '$b/1-2/1-2.1/1-2.1:1.0');
      expect(shares(), isFalse);
      // Listed, but gone by the time it is read.
      link('input', 'input3', '$b/1-2/1-2.3/1-2.3:1.0/input/input3');
      expect(shares(), isFalse);
    });

    // The list has no set order, so each in turn is the touch screen: at most
    // one of them is listed before every input that has gone.
    for (final touch in [1, 2, 3]) {
      test('passes over inputs that have gone, with the touch screen at '
          'input$touch', () {
        card(2, '$b/1-2/1-2.1/1-2.1:1.0');
        for (final index in [1, 2, 3]) {
          if (index == touch) {
            input(index, '$b/1-2/1-2.3/1-2.3:1.0');
          } else {
            link('input', 'input$index', '$b/1-3/input/input$index');
          }
        }
        expect(shares(), isTrue);
      });
    }

    test('is false where there is no sysfs', () {
      expect(
        soundCardSharesTouchController(2, sysfs: '${sys.path}/missing'),
        isFalse,
      );
    });
  });
}
