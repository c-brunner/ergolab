// SPDX-License-Identifier: MIT
// Copyright (c) 2026 Christian Brunner

import SwiftUI
import MapKit
import ErgoLabKit

/// The map of a course ride: the whole route, the part already ridden in a stronger colour and the rider's position,
/// which comes from the distance covered. The camera either follows the rider or shows the whole route.
struct CourseRideMap: View {
    let track: CourseTrack
    let distanceMeters: Double
    let sport: Sport
    /// Turn the map so that the direction of travel is up (as the live view looks), instead of north.
    var headingUp = false
    @State private var follows = true
    @State private var camera: MapCameraPosition = .automatic

    private var rider: CLLocationCoordinate2D? { track.coordinate(at: distanceMeters)?.coordinate }
    private var routeCoordinates: [CLLocationCoordinate2D] { track.points.coordinates }

    var body: some View {
        Map(position: $camera, interactionModes: []) {
            MapPolyline(coordinates: routeCoordinates).stroke(.gray.opacity(0.7), lineWidth: 5)
            MapPolyline(coordinates: track.covered(upTo: distanceMeters).coordinates).stroke(.blue, lineWidth: 5)
            if let rider { Marker("", systemImage: sport == .running ? "figure.run" : "figure.outdoor.cycle", coordinate: rider).tint(.orange) }
        }
        .mapControlVisibility(.hidden)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(alignment: .topTrailing) {
            Button {
                follows.toggle()
                updateCamera()
            } label: {
                Image(systemName: follows ? "scope" : "map").padding(8).background(.thinMaterial, in: Circle())
            }
            .padding(6)
            .accessibilityLabel(follows ? "Show whole route" : "Follow rider")
        }
        .onAppear(perform: updateCamera)
        .onChange(of: headingUp) { _, _ in updateCamera() }
        .onChange(of: Int(distanceMeters / 10)) { _, _ in if follows { updateCamera() } }   // about every 10 m
    }

    /// The compass direction of the route at the rider (degrees, 0 = north), taken from the route 40 m ahead.
    private var travelHeading: Double {
        guard let a = track.coordinate(at: distanceMeters), let b = track.coordinate(at: distanceMeters + 40),
              a.latitude != b.latitude || a.longitude != b.longitude else { return 0 }
        let phi1 = a.latitude * .pi / 180, phi2 = b.latitude * .pi / 180, dLambda = (b.longitude - a.longitude) * .pi / 180
        let y = sin(dLambda) * cos(phi2)
        let x = cos(phi1) * sin(phi2) - sin(phi1) * cos(phi2) * cos(dLambda)
        let degrees = atan2(y, x) * 180 / .pi
        return degrees < 0 ? degrees + 360 : degrees
    }

    private func updateCamera() {
        if follows, let rider {
            camera = .camera(MapCamera(centerCoordinate: rider, distance: 900, heading: headingUp ? travelHeading : 0))
        } else if let rect = routeCoordinates.mapRect() {
            camera = .rect(rect)
        }
    }
}
