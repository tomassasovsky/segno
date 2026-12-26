import 'package:bloc/bloc.dart';
import 'package:console_repository/console_repository.dart';
import 'package:equatable/equatable.dart';
import 'package:songs_repository/songs_repository.dart';

part 'playing_state.dart';

/// Which song is played, on every page. It follows the session that the console
/// has open.
class PlayingCubit extends Cubit<PlayingState> {
  // Following comes with a later part of SEG-295.
  // ignore_for_file: avoid_unused_constructor_parameters
  new({required ConsoleRepository console, required SongsRepository songs})
    : super(const PlayingState());
}
