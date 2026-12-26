part of 'download_cubit.dart';

/// The take that comes to this device, if one does.
class const DownloadState({final TakeDownload? download}) extends Equatable {
  @override
  List<Object?> get props => [download];
}
