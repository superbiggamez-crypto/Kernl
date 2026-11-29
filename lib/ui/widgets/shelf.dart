// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';

import '../app_theme.dart';
import 'artwork.dart';
import 'features/hover_card.dart';

class ShelfCard extends StatelessWidget {
  final String? artworkUrl;
  final String title;
  final String subtitle;
  final Color accent;
  final VoidCallback onTap;

  const ShelfCard({
    super.key,
    required this.artworkUrl,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.accent = AppColors.highlight,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 148,
      child: KernlHoverCard(
        onTap: onTap,
        semanticsLabel: '$title, $subtitle',
        borderRadius: BorderRadius.circular(AppRadius.card),
        child: PressableCard(
          padding: const EdgeInsets.all(10),
          color: accent.withValues(alpha: 0.35),
          onTap: onTap,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CachedArtwork(url: artworkUrl, size: 128, radius: AppRadius.card),
              const SizedBox(height: 10),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppFont.rowTitle,
              ),
              const SizedBox(height: 3),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AppFont.caption,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class Shelf extends StatelessWidget {
  final String title;
  final List<ShelfCard> cards;
  final Widget? trailing;

  const Shelf({
    super.key,
    required this.title,
    required this.cards,
    this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    if (cards.isEmpty) return const SizedBox.shrink();
    return Column(
      children: [
        SectionTitle(title: title, trailing: trailing),
        SizedBox(
          height: 214,
          child: ListView.separated(
            key: PageStorageKey<String>('shelf_$title'),
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            itemCount: cards.length,
            separatorBuilder: (_, __) => const SizedBox(width: 12),
            itemBuilder: (context, index) => cards[index],
          ),
        ),
      ],
    );
  }
}
