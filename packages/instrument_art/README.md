# instrument_art

The pictures of Segno's 19 instrument sounds, one PNG per sound id, drawn
from the accepted instrument catalogue (segno-design
`docs/design/instrument-catalogue.js`, `art()`) and listed with their SHA-256
in `assets/manifest.json`. It holds no engine, catalogue or screen: the
engine defines the sounds, and the Instruments page draws these pictures
beside them.

```dart
Image.asset(instrumentArtAsset('piano'), package: instrumentArtPackage);
```
