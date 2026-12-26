import 'package:bloc/bloc.dart';
import 'package:console_repository/console_repository.dart';
import 'package:equatable/equatable.dart';
import 'package:takes_repository/takes_repository.dart';

part 'download_state.dart';

/// The download that goes on whatever page is open. It gives it the console's
/// new access when a link comes back.
class DownloadCubit extends Cubit<DownloadState> {
  // The download comes with a later part of SEG-295.
  // ignore_for_file: avoid_unused_constructor_parameters
  new({required ConsoleRepository console, required TakesRepository takes})
    : super(const DownloadState());
}
