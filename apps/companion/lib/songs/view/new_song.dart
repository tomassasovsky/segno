import 'package:companion/l10n/l10n.dart';
import 'package:companion/songs/cubit/songs_cubit.dart';
import 'package:companion/songs/view/songs_page.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// Asks for a name, makes the song and shows it.
Future<void> makeNewSong(BuildContext context) async {
  final songs = context.read<SongsCubit>();
  final l10n = context.l10n;
  final name = await showNameDialog(
    context: context,
    title: l10n.songsNew,
    name: l10n.songsNew,
    fieldLabel: l10n.nameLabel,
    saveLabel: l10n.songsMake,
    cancelLabel: l10n.cancel,
    emptyError: l10n.nameEmpty,
  );
  if (name == null) return;
  songs.makeSong(name, verse: l10n.songsVerse, chorus: l10n.songsChorus);
  if (context.mounted) SongsView.showSong(context);
}
