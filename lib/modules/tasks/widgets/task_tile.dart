import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../../core/models/task_model.dart';

class TaskTile extends StatelessWidget {
  final TaskModel task;
  final VoidCallback onDone;
  final bool isCompletedToday;

  const TaskTile({
    super.key,
    required this.task,
    required this.onDone,
    this.isCompletedToday = false,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: Container(
        constraints: BoxConstraints(minHeight: Get.height * 0.1),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
        decoration: BoxDecoration(
          color: const Color(0xFFF3F6F7),
          borderRadius: BorderRadius.circular(22),
          border: Border.all(
            color: const Color(0xFFE1E6E8),
          ),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.04),
              blurRadius: 8,
              offset: const Offset(0, 3),
            ),
          ],
        ),
        child: Row(
          children: [

            // LEFT ICON
            ExcludeSemantics(
              child: Image.asset(
                'assets/images/task3.png',
                width: Get.width * 0.1,
                height: Get.width * 0.12,
                fit: BoxFit.contain,
              ),
            ),

            const SizedBox(width: 14),

            // TEXT
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    task.dosage != null && task.dosage!.isNotEmpty
                        ? '${task.title} • ${task.dosage}'
                        : task.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.nunito(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      decoration: isCompletedToday ? TextDecoration.lineThrough : null,
                      color: isCompletedToday ? Colors.black45 : Colors.black87,
                    ),
                  ),
                  const SizedBox(height: 6),
                  if (task.datetime != null)
                    Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        Text(
                          _friendlyDate(task.datetime!),
                          style: GoogleFonts.nunito(
                            fontSize: 13,
                            color: Colors.black54,
                          ),
                        ),
                        if (task.alarmEnabled)
                          const Icon(Icons.alarm, size: 16, color: Colors.black54),
                        if (task.taskType == 'medicine')
                          Image.asset(
                            'assets/images/pill.png',
                            width: 16,
                            height: 16,
                            fit: BoxFit.contain,
                            color: Colors.black54,
                          ),
                        if (task.repeatType != 'none')
                          const Icon(Icons.repeat, size: 16, color: Colors.black54),
                      ],
                    ),
                ],
              ),
            ),

            const SizedBox(width: 8),

            // Task completed button right (>= 48x48dp touch target)
            Semantics(
              button: true,
              label: isCompletedToday
                  ? '${task.title} completed today'
                  : 'Mark ${task.title} as completed',
              excludeSemantics: true,
              onTap: isCompletedToday ? null : onDone,
              child: InkWell(
                customBorder: const CircleBorder(),
                onTap: isCompletedToday ? null : onDone,
                child: Container(
                  height: 48,
                  width: 48,
                  decoration: BoxDecoration(
                    color: isCompletedToday ? const Color(0xFF7AB7A7) : Colors.white,
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: isCompletedToday ? const Color(0xFF7AB7A7) : Colors.grey.shade300,
                    ),
                  ),
                  child: Icon(
                    Icons.task_alt_rounded,
                    color: isCompletedToday ? Colors.white : Colors.black87,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }


}



String _friendlyDate(String iso) {
  try {
    final d = DateTime.parse(iso).toLocal();

    final hour12 = d.hour % 12 == 0 ? 12 : d.hour % 12;
    final minute = d.minute.toString().padLeft(2, '0');
    final period = d.hour >= 12 ? 'PM' : 'AM';

    return '${d.day}/${d.month}/${d.year} • $hour12:$minute $period';
  } catch (_) {
    return iso;
  }
}

