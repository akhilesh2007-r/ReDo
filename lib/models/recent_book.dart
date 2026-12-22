/// Represents a locally opened PDF book and the user's reading progress.
class RecentBook {
  const RecentBook({
    required this.filePath,
    required this.title,
    required this.lastPage,
    required this.totalPages,
    required this.lastOpenedAt,
  });

  final String filePath;
  final String title;
  final int lastPage;
  final int totalPages;
  final DateTime lastOpenedAt;

  double get progress {
    if (totalPages <= 0) return 0;
    return (lastPage / totalPages).clamp(0.0, 1.0);
  }

  RecentBook copyWith({
    String? filePath,
    String? title,
    int? lastPage,
    int? totalPages,
    DateTime? lastOpenedAt,
  }) {
    return RecentBook(
      filePath: filePath ?? this.filePath,
      title: title ?? this.title,
      lastPage: lastPage ?? this.lastPage,
      totalPages: totalPages ?? this.totalPages,
      lastOpenedAt: lastOpenedAt ?? this.lastOpenedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'filePath': filePath,
        'title': title,
        'lastPage': lastPage,
        'totalPages': totalPages,
        'lastOpenedAt': lastOpenedAt.toIso8601String(),
      };

  factory RecentBook.fromJson(Map<String, dynamic> json) {
    return RecentBook(
      filePath: json['filePath'] as String,
      title: json['title'] as String,
      lastPage: (json['lastPage'] as num?)?.toInt() ?? 1,
      totalPages: (json['totalPages'] as num?)?.toInt() ?? 0,
      lastOpenedAt: DateTime.tryParse(json['lastOpenedAt'] as String? ?? '') ??
          DateTime.now(),
    );
  }
}
