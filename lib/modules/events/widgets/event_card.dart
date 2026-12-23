import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../../../core/models/event_model.dart';
import 'event_details_dialog.dart';

const Color kTeal = Color(0xFF7AB7A7);

class EventCardCompact extends StatelessWidget {
  final EventModel event;
  const EventCardCompact({super.key, required this.event});

  String _friendlyDate(DateTime dateTime) {
    final d = dateTime.toLocal();

    return '${d.day}/${d.month}/${d.year} • '
        '${d.hour.toString().padLeft(2, '0')}:'
        '${d.minute.toString().padLeft(2, '0')}';
  }
  Widget _iconForCategory(String c, double size) {
    switch (c) {
      case 'Medication':
        return Image.asset(
          'assets/images/pill.png',
          width: size,
          height: size,
          fit: BoxFit.contain,
          color: Colors.white,
        );

      case 'Appointment':
        return Icon(Icons.medical_services, color: Colors.white, size: size);

      case 'Vitals':
        return Icon(Icons.favorite, color: Colors.white, size: size);

      case 'Activity':
        return Icon(Icons.directions_walk, color: Colors.white, size: size);

      case 'Reminder':
        return Icon(Icons.notifications, color: Colors.white, size: size);

      default:
        return Icon(Icons.event, color: Colors.white, size: size);
    }
  }


  Color _colorForCategory(String c) {
    switch (c) {
      case 'Medication':
        return Colors.orange.shade300;
      case 'Appointment':
        return Colors.blue.shade300;
      case 'Vitals':
        return Colors.red.shade300;
      case 'Activity':
        return Colors.green.shade300;
      case 'Reminder':
        return Colors.purple.shade300;
      default:
        return kTeal.withAlpha(100);
    }
  }

  @override
  Widget build(BuildContext context) {
    final screenW = MediaQuery.sizeOf(context).width;
    final scale = MediaQuery.textScalerOf(context).scale(1.0).clamp(1.0, 2.2);

    return Semantics(
      button: true,
      label: '${event.title}, ${_friendlyDate(event.eventTime)}, ${event.category}. Double tap for details.',
      excludeSemantics: true,
      onTap: () {
        showDialog(context: context, builder: (_) => EventDetailsDialog(event: event));
      },
      child: InkWell(
        borderRadius: BorderRadius.circular(22),
        onTap: () {
          showDialog(context: context, builder: (_) => EventDetailsDialog(event: event));
        },
        child: Container(
          width: (screenW * 0.72).clamp(240.0, 340.0),
          constraints: BoxConstraints(minHeight: 112 * scale.clamp(1.0, 1.8)),
          margin: const EdgeInsets.only(right: 16),
          decoration: BoxDecoration(
            color: const Color(0xFFF3F6F7),
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: const Color(0xFFE1E6E8)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.04),
                blurRadius: 8,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              // Left side Icon bubble
              Container(
                width: (screenW * 0.14).clamp(48.0, 62.0),
                height: (screenW * 0.14).clamp(48.0, 62.0),
                decoration: BoxDecoration(
                  color: _colorForCategory(event.category),
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: [
                    BoxShadow(
                      color: _colorForCategory(event.category).withValues(alpha: 0.3),
                      blurRadius: 10,
                      offset: const Offset(0, 4),
                    )
                  ],
                ),
                child: Center(
                  child: _iconForCategory(
                    event.category,
                    (screenW * 0.075).clamp(24.0, 32.0),
                  ),
                ),
              ),

              const SizedBox(width: 14),

              // Right side text
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text(
                      event.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.nunito(
                        fontWeight: FontWeight.w800,
                        fontSize: (screenW * 0.042).clamp(14.0, 18.0),
                        color: Colors.black87,
                      ),
                    ),

                    const SizedBox(height: 6),

                    Text(
                      _friendlyDate(event.eventTime),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.nunito(
                        color: Colors.black54,
                        fontSize: (screenW * 0.0335).clamp(12.0, 15.0),
                      ),
                    ),

                    const SizedBox(height: 8),

                    // Category chip
                    Flexible(
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                        decoration: BoxDecoration(
                          color: Colors.white.withAlpha(65),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: kTeal.withValues(alpha: 0.3)),
                        ),
                        child: Text(
                          event.category,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: GoogleFonts.nunito(
                            fontSize: (screenW * 0.0335).clamp(12.0, 15.0),
                            color: kTeal,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}