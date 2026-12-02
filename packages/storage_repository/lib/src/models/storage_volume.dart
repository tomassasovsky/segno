/// Total and free bytes of a volume the Storage page and the recorder can fill.
///
/// Free is the filesystem's available figure, not total minus used. Total is
/// the whole volume.
typedef StorageVolume = ({int totalBytes, int freeBytes});
