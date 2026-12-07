package com.mentra.crust.navigation

import android.app.Activity

/** SDK-free navigation boundary for Easy2See, which has no navigation miniapp. */
object NavigationManager {
  const val available = false
  const val unavailableMessage = "navigation unavailable in Easy2See"

  data class ManeuverPayload(
    val maneuverType: String,
    val distanceMeters: Int,
    val fromRoad: String?,
    val toRoad: String?,
    val nextStepRoad: String?,
    val distanceToDestinationMeters: Int = -1,
    val timeToDestinationSeconds: Int = -1,
    val currentSpeedMps: Float? = null,
    val speedLimitMps: Float? = null,
    val routeHeadingDeg: Float? = null,
    val instruction: String? = null,
  )
  data class LocationPayload(val lat: Double, val lng: Double, val accuracy: Float?, val timestamp: Long)
  data class RoutePoint(val lat: Double, val lng: Double)
  data class RouteStep(
    val lat: Double,
    val lng: Double,
    val routeIndex: Int,
    val road: String?,
    val maneuver: String,
    val distanceMeters: Int,
  )
  interface Callbacks {
    fun onManeuver(payload: ManeuverPayload)
    fun onRerouting()
    fun onArrived()
    fun onError(message: String)
    fun onLocation(payload: LocationPayload)
    fun onRoute(points: List<RoutePoint>, steps: List<RouteStep>?)
    fun onOffRoute(perpendicularDistanceMeters: Double)
  }
  data class StartOptions(
    val stops: List<Pair<Double, Double>>,
    val mode: String = "driving",
    val avoidHighways: Boolean = false,
    val avoidTolls: Boolean = false,
    val avoidFerries: Boolean = false,
    val simulate: Boolean = false,
    val speedMultiplier: Float = 1f,
  )

  fun start(activity: Activity, options: StartOptions, callbacks: Callbacks) {
    callbacks.onError(unavailableMessage)
  }
  fun ensureTermsAccepted(activity: Activity, onResult: (Boolean) -> Unit) {
    onResult(false)
  }
  fun resetTermsAccepted(activity: Activity): Unit = throw UnsupportedOperationException(unavailableMessage)
  fun stop(): Unit = throw UnsupportedOperationException(unavailableMessage)
  fun simulateDeviation(offsetMeters: Double): Unit = throw UnsupportedOperationException(unavailableMessage)
  fun setWrongSidewalkOffset(enabled: Boolean): Unit = throw UnsupportedOperationException(unavailableMessage)
  fun setSkipCrossings(enabled: Boolean): Unit = throw UnsupportedOperationException(unavailableMessage)
}
