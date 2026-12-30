/// Where the Library's audio exports land on a drive (plan section 4.3).
abstract final class AudioExportFolders {
  /// Recordings: `Segno/Performances/<name>.wav`, its parts, or a DAW
  /// package directory.
  static const String performances = 'Segno/Performances';

  /// Session mixdowns, stems and backups: `Segno/Sessions/<name>.wav`,
  /// `Segno/Sessions/<name> stems/` and `Segno/Sessions/<id>/`.
  static const String sessions = 'Segno/Sessions';

  /// Saved sounds, My sounds' copies: `Segno/Sounds/<name>.json`.
  static const String sounds = 'Segno/Sounds';

  /// Selected tracks saved as one file: `Segno/Saved audio/<name>.wav`.
  static const String savedAudio = 'Segno/Saved audio';
}

/// [name] made safe as a file or directory name on the FAT32 and exFAT drives
/// the appliance writes: the characters those refuse become `-`, and the
/// trailing dots and spaces they drop are trimmed.
String driveSafeName(String name) {
  final safe = name
      .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '-')
      .replaceAll(RegExp(r'[. ]+$'), '')
      .trim();
  return safe.isEmpty ? '-' : safe;
}
