import 'package:flutter/material.dart';
import 'package:google_maps_flutter/google_maps_flutter.dart';

class CaregiverMap extends StatefulWidget {
  final double lat;
  final double lng;
  final bool isActive;
  final void Function(GoogleMapController) onMapCreated;
  final VoidCallback? onMapDisposed;

  const CaregiverMap({
    super.key,
    required this.lat,
    required this.lng,
    required this.onMapCreated,
    this.isActive = true,
    this.onMapDisposed,
  });

  @override
  State<CaregiverMap> createState() => _CaregiverMapState();
}

class _CaregiverMapState extends State<CaregiverMap> {
  double? _lastMarkerLat;
  double? _lastMarkerLng;
  Set<Marker> _cachedMarkers = const {};
  bool _hasEverBeenActive = false;

  @override
  void initState() {
    super.initState();
    _hasEverBeenActive = widget.isActive;
  }

  Set<Marker> _resolveMarkers() {
    if (_lastMarkerLat != widget.lat || _lastMarkerLng != widget.lng) {
      _lastMarkerLat = widget.lat;
      _lastMarkerLng = widget.lng;
      _cachedMarkers = {
        Marker(
          markerId: const MarkerId("receiver"),
          position: LatLng(widget.lat, widget.lng),
        ),
      };
    }
    return _cachedMarkers;
  }

  @override
  void didUpdateWidget(covariant CaregiverMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !_hasEverBeenActive) {
      _hasEverBeenActive = true;
    }
  }

  @override
  void dispose() {
    widget.onMapDisposed?.call();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_hasEverBeenActive) {
      // Lightweight placeholder matching the dashboard mint palette until first visit.
      return const ColoredBox(color: Color(0xFFeaf4f2));
    }

    // Keep the native GoogleMap alive via Offstage so tab switches never
    // destroy/recreate the platform map surface.
    return Stack(
      fit: StackFit.expand,
      children: [
        if (!widget.isActive) const ColoredBox(color: Color(0xFFeaf4f2)),
        Offstage(
          offstage: !widget.isActive,
          child: IgnorePointer(
            ignoring: !widget.isActive,
            child: GoogleMap(
              key: const ValueKey('caregiver_home_map'),
              initialCameraPosition: CameraPosition(
                target: LatLng(
                  widget.lat == 0 ? 20.5937 : widget.lat,
                  widget.lng == 0 ? 78.9629 : widget.lng,
                ),
                zoom: 14,
              ),
              markers: _resolveMarkers(),
              zoomControlsEnabled: false,
              onMapCreated: widget.onMapCreated,
            ),
          ),
        ),
      ],
    );
  }
}
