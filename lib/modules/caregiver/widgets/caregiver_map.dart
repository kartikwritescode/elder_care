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
    if (oldWidget.isActive && !widget.isActive) {
      widget.onMapDisposed?.call();
    }
  }

  @override
  void dispose() {
    widget.onMapDisposed?.call();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.isActive) {
      // Lightweight placeholder matching the dashboard mint palette while
      // the Location screen owns the single active GoogleMap surface.
      return const ColoredBox(color: Color(0xFFeaf4f2));
    }

    return GoogleMap(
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
    );
  }
}
