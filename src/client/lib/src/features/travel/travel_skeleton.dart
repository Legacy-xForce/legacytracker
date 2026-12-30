import 'package:flutter/material.dart';

import '../../core/tokens.dart';

class TravelSkeletonBlock extends StatelessWidget {
  const TravelSkeletonBlock({super.key, this.width, required this.height});

  final double? width;
  final double height;

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: height,
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      borderRadius: AppShape.full,
    ),
  );
}
