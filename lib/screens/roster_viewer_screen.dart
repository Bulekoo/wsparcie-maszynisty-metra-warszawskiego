import 'package:flutter/material.dart';

import '../models/roster_entry.dart';

class RosterViewerScreen extends StatefulWidget {
  final RosterEntry entry;
  final int initialPage;

  const RosterViewerScreen({super.key, required this.entry, this.initialPage = 0});

  @override
  State<RosterViewerScreen> createState() => _RosterViewerScreenState();
}

class _RosterViewerScreenState extends State<RosterViewerScreen> {
  late final PageController _pageController;
  late int _currentPage;

  @override
  void initState() {
    super.initState();
    _currentPage = widget.initialPage;
    _pageController = PageController(initialPage: widget.initialPage);
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pages = widget.entry.pages;

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: Text(
          pages.length > 1
              ? '${widget.entry.label} (${_currentPage + 1}/${pages.length})'
              : widget.entry.label,
        ),
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
      ),
      body: pages.isEmpty
          ? const Center(
              child: Text('Ten grafik nie zawiera żadnych plików', style: TextStyle(color: Colors.white)),
            )
          : Stack(
              children: [
                PageView.builder(
                  controller: _pageController,
                  itemCount: pages.length,
                  onPageChanged: (index) => setState(() => _currentPage = index),
                  itemBuilder: (context, index) => _RosterPageView(page: pages[index]),
                ),
                // Powiększanie zdjęcia (InteractiveViewer) przechwytuje gesty
                // przeciągania, więc przełączanie stron między nimi wymaga
                // osobnych przycisków zamiast przesuwania palcem.
                if (pages.length > 1) ...[
                  if (_currentPage > 0)
                    Positioned(
                      left: 8,
                      top: 0,
                      bottom: 0,
                      child: Center(
                        child: _PageNavButton(
                          icon: Icons.chevron_left,
                          onPressed: () => _pageController.previousPage(
                            duration: const Duration(milliseconds: 200),
                            curve: Curves.easeOut,
                          ),
                        ),
                      ),
                    ),
                  if (_currentPage < pages.length - 1)
                    Positioned(
                      right: 8,
                      top: 0,
                      bottom: 0,
                      child: Center(
                        child: _PageNavButton(
                          icon: Icons.chevron_right,
                          onPressed: () => _pageController.nextPage(
                            duration: const Duration(milliseconds: 200),
                            curve: Curves.easeOut,
                          ),
                        ),
                      ),
                    ),
                ],
              ],
            ),
    );
  }
}

class _PageNavButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onPressed;

  const _PageNavButton({required this.icon, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.black45,
      shape: const CircleBorder(),
      child: IconButton(
        icon: Icon(icon, color: Colors.white),
        onPressed: onPressed,
      ),
    );
  }
}

class _RosterPageView extends StatelessWidget {
  final RosterPage page;

  const _RosterPageView({required this.page});

  @override
  Widget build(BuildContext context) {
    if (!page.isImage) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.description, size: 64, color: Colors.white70),
            const SizedBox(height: 16),
            Text(page.fileName, style: const TextStyle(color: Colors.white)),
            const SizedBox(height: 8),
            const Text(
              'Ten typ pliku nie ma podglądu w aplikacji — pobierz go, aby otworzyć.',
              style: TextStyle(color: Colors.white70),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );
    }

    return InteractiveViewer(
      minScale: 0.5,
      maxScale: 5,
      child: Center(
        child: Image.network(
          page.downloadUrl,
          fit: BoxFit.contain,
          loadingBuilder: (context, child, progress) {
            if (progress == null) return child;
            return const CircularProgressIndicator();
          },
          errorBuilder: (context, error, stackTrace) => const Text(
            'Nie udało się wczytać zdjęcia',
            style: TextStyle(color: Colors.white),
          ),
        ),
      ),
    );
  }
}
