import 'package:companion/playing/playing.dart';
import 'package:companion/words/cubit/words_cubit.dart';
import 'package:companion/words/view/words_view.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:songs_repository/songs_repository.dart';

/// The words of the song, large, and what comes next.
class const WordsPage({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (context) => WordsCubit(
      console: context.read<ConsoleRepository>(),
      songs: context.read<SongsRepository>(),
    ),
    child: const PlayingScaffold(child: WordsView()),
  );
}
