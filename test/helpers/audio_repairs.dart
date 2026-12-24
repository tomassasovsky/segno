import 'package:session_repository/session_repository.dart';

/// The recordings of a session that cannot open: one missing that two tracks
/// play, and one damaged.
const repairRecordings = [
  AudioToRepair(
    problem: AudioProblem.missing,
    identity: _identity,
    files: ['audio/a.wav'],
    places: [
      AudioPlace(channel: 1, lane: 0, layer: 0),
      AudioPlace(channel: 2, lane: 0, layer: 0),
    ],
  ),
  AudioToRepair(
    problem: AudioProblem.damaged,
    identity: SessionAudioIdentity(
      audioId: 'sha256:b',
      frames: 96000,
      sampleRate: 48000,
      channels: 1,
    ),
    files: ['audio/b.wav'],
    places: [AudioPlace(channel: 1, lane: 1, layer: 2)],
  ),
];

/// One no copy can be checked against.
const unverifiedRecording = AudioToRepair(
  problem: AudioProblem.missing,
  identity: null,
  files: ['track3_lane0_L0.wav'],
  places: [AudioPlace(channel: 3, lane: 0, layer: 1, heard: true)],
);

const _identity = SessionAudioIdentity(
  audioId: 'sha256:a',
  frames: 96000,
  sampleRate: 48000,
  channels: 1,
);

/// A copy in another session on Internal.
const internalCopy = AudioCopy(
  path: '/sessions/s-b/audio/a.wav',
  sessionName: 'Evening loop (2)',
  onDrive: false,
);
