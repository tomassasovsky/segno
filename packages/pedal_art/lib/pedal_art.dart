/// Segno's effect pedals, drawn in code.
///
/// `FxStompPedal` draws an `FxStompFace`: a look from `kFxStompSpecs`, its
/// knobs and its LED. `FxStompTextures` holds the tiles the finishes are
/// painted with, and `StillPicture` keeps finished artwork as a picture.
library;

export 'src/font_licenses.dart';
export 'src/fx_stomp_face.dart';
export 'src/fx_stomp_graphics.dart' show fxStompPaintText;
export 'src/fx_stomp_pedal.dart';
export 'src/fx_stomp_spec.dart';
export 'src/fx_stomp_textures.dart';
export 'src/still_picture.dart';
