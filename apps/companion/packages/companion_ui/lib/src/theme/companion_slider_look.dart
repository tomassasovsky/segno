import 'package:companion_ui/src/theme/companion_scale.dart';
import 'package:material_ui/material_ui.dart';

/// How the sliders, the faders and the knobs are drawn and how they move. All
/// of them are one flat block with a white edge at the value.
class CompanionSliderLook extends ThemeExtension<CompanionSliderLook> {
  /// The look at [scale].
  new(CompanionScale scale)
    : block = scale(46),
      leastBlock = scale(28),
      corner = scale(7),
      gap = scale(8),
      faderGap = scale(10),
      lineBox = scale(32),
      lineMark = scale(20),
      lineMarkGrowth = scale(6),
      middleMark = scale(16),
      lineMiddleMark = scale(12),
      spill = scale(26),
      faderSpill = scale(34),
      dial = scale(132),
      dialRing = scale(14);

  /// The ground of a block that lies. It lets a little of what is behind
  /// through, so it is as dark against a card as against the page.
  final Color ground = const Color(0x0FFFFFFF);

  /// The ground of a block that stands.
  final Color faderGround = const Color(0xFF08080A);

  /// Under the colour of the fill.
  final Color under = const Color(0xFF0B0B0E);

  /// The line of a small pan.
  final Color line = const Color(0xFF26262C);

  /// The marks at the middle and at 0 dB.
  final Color mark = const Color(0xFF5A5A64);

  /// The mark at 0 dB where the fill covers it.
  final Color markOnFill = const Color(0x66000000);

  /// The edge at the value.
  final Color edge = const Color(0xFFFFFFFF);

  /// How high a block is that lies.
  final double block;

  /// How low a block may get where many are under each other.
  final double leastBlock;

  /// The corner of a block.
  final double corner;

  /// Between a value and the block under it.
  final double gap;

  /// Between a value and the block under it that stands.
  final double faderGap;

  /// How much room the line of a small pan has.
  final double lineBox;

  /// How long the mark of a small pan is.
  final double lineMark;

  /// How much longer it is under a finger.
  final double lineMarkGrowth;

  /// How long the mark at the middle of a block is.
  final double middleMark;

  /// How long the mark at the middle of a small pan is.
  final double lineMiddleMark;

  /// How far the light goes past the edge at most.
  final double spill;

  /// How far it goes past the edge of a block that stands.
  final double faderSpill;

  /// How wide the ring of a knob is from side to side.
  final double dial;

  /// How thick that ring is.
  final double dialRing;

  /// How thick the edge is.
  final double edgeWidth = 3;

  /// How much thicker the edge is under a finger.
  final double edgeGrowth = 1.5;

  /// How thick the line of a small pan is.
  final double lineWidth = 3;

  /// How thick the mark of a small pan is.
  final double lineMarkWidth = 5;

  /// How much thicker it is under a finger.
  final double lineMarkWidthGrowth = 2;

  /// The corner of the mark of a small pan.
  final double lineMarkCorner = 1.5;

  /// How thick the mark at the middle of a small pan is.
  final double lineMiddleWidth = 2;

  /// How strong the colour of a small pan is without light.
  final double lineFill = .6;

  /// How thick the marks at the middle and at 0 dB are.
  final double markWidth = 1.5;

  /// How thick a bar of the loop is.
  final double bar = 2;

  /// How many bars a loop has.
  final int bars = 76;

  /// How much of the block the loudest bar takes.
  final double barShare = .76;

  /// How much of that shows where the loop is silent.
  final double barFloor = .07;

  /// How much longer the light makes the bars right behind the edge.
  final double barSwing = .12;

  /// How far behind the edge that is felt.
  final double barReach = 70;

  /// How clear the loop is ahead of the edge.
  final double barAhead = .26;

  /// How dark it is on the fill.
  final double barBehind = .3;

  /// How much darker right behind the edge.
  final double barNear = .2;

  /// How strong the colour of the fill is without light.
  final double fill = .68;

  /// How much light adds to all of the fill.
  final double fillLight = .12;

  /// How strong the light behind the edge is at rest.
  final double glow = .12;

  /// How far behind the edge it reaches, as a share of the block.
  final double glowReach = .55;

  /// How far it reaches in a block that stands.
  final double faderGlowReach = .42;

  /// How strong the light past the edge is.
  final double spillLight = .42;

  /// How much light a finger adds.
  final double touchLight = .35;

  /// How much larger the value is written under a finger.
  final double textGrowth = .14;

  /// How the edge and the value grow under a finger.
  final SpringDescription press = const SpringDescription(
    mass: 1,
    stiffness: 620,
    damping: 34,
  );

  /// How they go back.
  final SpringDescription release = const SpringDescription(
    mass: 1,
    stiffness: 380,
    damping: 25,
  );

  /// How the edge goes to a value that no finger dragged it to.
  final SpringDescription settle = const SpringDescription(
    mass: 1,
    stiffness: 300,
    damping: 32,
  );

  /// How fast the light comes, for each second.
  final double lightRise = 60;

  /// How fast it goes.
  final double lightFall = 9;

  // One look: only the scale differs, and that makes a new set.
  @override
  CompanionSliderLook copyWith() => this;

  @override
  CompanionSliderLook lerp(CompanionSliderLook? other, double t) =>
      other == null || t < .5 ? this : other;
}
