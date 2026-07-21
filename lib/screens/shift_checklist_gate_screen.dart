import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/checklist.dart';
import '../providers/checklist_provider.dart';

/// Ekran pośredni pokazywany przy rozpoczęciu/zakończeniu służby: prezentuje
/// checklistę pasującą do [category] (np. "przed_jazda" / "po_jezdzie") i po
/// naciśnięciu przycisku zwraca liczbę wykonanych/wszystkich pozycji, żeby
/// dało się je zapisać w raporcie ze zmiany.
class ShiftChecklistGateScreen extends StatefulWidget {
  final String category;
  final String title;
  final String ctaLabel;

  const ShiftChecklistGateScreen({
    super.key,
    required this.category,
    required this.title,
    required this.ctaLabel,
  });

  @override
  State<ShiftChecklistGateScreen> createState() => _ShiftChecklistGateScreenState();
}

class _ShiftChecklistGateScreenState extends State<ShiftChecklistGateScreen> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final provider = context.read<ChecklistProvider>();
      if (provider.checklists.isEmpty) provider.loadChecklists();
    });
  }

  Checklist? _findChecklist(List<Checklist> checklists) {
    for (final c in checklists) {
      if (c.category == widget.category) return c;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<ChecklistProvider>();
    final checklist = _findChecklist(provider.checklists);
    final completed = checklist == null ? <int>{} : provider.completedItemIds(checklist.id!);

    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: provider.isLoading
          ? const Center(child: CircularProgressIndicator())
          : checklist == null
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Text('Brak checklisty dla tego etapu — możesz przejść dalej.'),
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.all(12),
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        '${completed.length}/${checklist.items.length} wykonane',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                    ...checklist.items.map((item) => CheckboxListTile(
                          value: completed.contains(item.id),
                          title: Text(item.text),
                          onChanged: (checked) => provider.toggleItem(
                            checklist.id!,
                            item.id!,
                            checked ?? false,
                          ),
                        )),
                  ],
                ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: FilledButton(
            onPressed: () => Navigator.pop(context, {
              'done': completed.length,
              'total': checklist?.items.length ?? 0,
            }),
            child: Text(widget.ctaLabel),
          ),
        ),
      ),
    );
  }
}
