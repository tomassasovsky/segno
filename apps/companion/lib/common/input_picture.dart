import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';

/// The picture of what is plugged into an input.
extension InputPicture on InputSource {
  CompanionIcons get icon => switch (this) {
    InputSource.guitar => CompanionIcons.guitar,
    InputSource.keys ||
    InputSource.synth ||
    InputSource.instrument => CompanionIcons.keyboard,
    InputSource.drum => CompanionIcons.kick,
    InputSource.pads => CompanionIcons.beat,
    InputSource.mic || InputSource.unknown => CompanionIcons.microphone,
  };
}
