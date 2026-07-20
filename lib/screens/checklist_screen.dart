import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/checklist_provider.dart';

class ChecklistScreen extends StatelessWidget {
  const ChecklistScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final checklistProvider = context.watch<ChecklistProvider>();

    return DefaultTabController(
      length: checklistProvider.checklists.isEmpty ? 1 : checklistProvider.checklists.length,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Checklisty'),
          bottom: checklistProvider.checklists.isEmpty
              ? null
              : TabBar(
                  isScrollable: true,
                  tabs:
                      checklistProvider.checklists.map((c) => Tab(text: c.name)).toList(),
                ),
        ),
        body: checklistProvider.isLoading
            ? const Center(child: CircularProgressIndicator())
            : checklistProvider.checklists.isEmpty
                ? const Center(child: Text('Brak checklist'))
                : TabBarView(
                    children: checklistProvider.checklists.map((checklist) {
                      final completed = checklistProvider.completedItemIds(checklist.id!);
                      return ListView(
                        padding: const EdgeInsets.all(12),
                        children: [
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 8),
                            child: Text(
                              '${completed.length}/${checklist.items.length} wykonane dzisiaj',
                              style: const TextStyle(fontWeight: FontWeight.w600),
                            ),
                          ),
                          ...checklist.items.map((item) => CheckboxListTile(
                                value: completed.contains(item.id),
                                title: Text(item.text),
                                onChanged: (checked) => checklistProvider.toggleItem(
                                  checklist.id!,
                                  item.id!,
                                  checked ?? false,
                                ),
                              )),
                        ],
                      );
                    }).toList(),
                  ),
      ),
    );
  }
}
