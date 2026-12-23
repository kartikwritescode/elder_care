class EventModel {
  final int? id;
  final String title;
  final DateTime eventTime;
  final String category;
  final String notes;
  final String receiverId;

  EventModel({
    this.id,
    required this.title,
    required this.eventTime,
    required this.category,
    required this.notes,
    required this.receiverId,
  });

  Map<String, dynamic> toMap() {
    return {
      if (id != null) 'id': id,
      'title': title,
      'event_time': eventTime.toUtc().toIso8601String(),
      'category': category,
      'notes': notes,
      'receiver_id': receiverId,
    };
  }

  factory EventModel.fromMap(Map<String, dynamic> map) {
    final rawId = map['id'];
    final int? parsedId;
    if (rawId is int) {
      parsedId = rawId;
    } else if (rawId is num) {
      parsedId = rawId.toInt();
    } else {
      parsedId = int.tryParse(rawId?.toString() ?? '');
    }

    final rawEventTime = map['event_time']?.toString();
    final parsedTime = rawEventTime != null
        ? (DateTime.tryParse(rawEventTime)?.toLocal() ?? DateTime.now())
        : DateTime.now();

    return EventModel(
      id: parsedId,
      title: (map['title'] ?? '').toString(),
      eventTime: parsedTime,
      category: (map['category'] ?? 'General').toString(),
      notes: (map['notes'] ?? '').toString(),
      receiverId: (map['receiver_id'] ?? '').toString(),
    );
  }
}