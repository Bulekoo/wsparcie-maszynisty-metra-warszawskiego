class ChecklistItem {
  final int? id;
  final int checklistId;
  final int order;
  final String text;

  ChecklistItem({
    this.id,
    required this.checklistId,
    required this.order,
    required this.text,
  });

  Map<String, dynamic> toMap() => {
        'id': id,
        'checklistId': checklistId,
        'sortOrder': order,
        'text': text,
      };

  factory ChecklistItem.fromMap(Map<String, dynamic> map) => ChecklistItem(
        id: map['id'] as int?,
        checklistId: map['checklistId'] as int,
        order: map['sortOrder'] as int,
        text: map['text'] as String,
      );
}

class Checklist {
  final int? id;
  final String name;
  final String category;
  final List<ChecklistItem> items;

  Checklist({
    this.id,
    required this.name,
    required this.category,
    this.items = const [],
  });

  Map<String, dynamic> toMap() => {
        'id': id,
        'name': name,
        'category': category,
      };

  factory Checklist.fromMap(Map<String, dynamic> map) => Checklist(
        id: map['id'] as int?,
        name: map['name'] as String,
        category: map['category'] as String,
      );

  Checklist copyWith({List<ChecklistItem>? items}) => Checklist(
        id: id,
        name: name,
        category: category,
        items: items ?? this.items,
      );
}
