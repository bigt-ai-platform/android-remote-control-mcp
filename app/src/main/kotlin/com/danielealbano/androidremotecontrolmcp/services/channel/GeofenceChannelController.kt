package com.danielealbano.androidremotecontrolmcp.services.channel

import android.content.Intent
import kotlinx.coroutines.CoroutineScope

/**
 * Flavor seam for geofence event-channel integration. The FOSS build binds the inert no-op implementation.
 */
interface GeofenceChannelController {
    /** Called when the event channel starts; begins observing geofence config and dispatching. */
    fun onChannelStarted(
        dispatcher: EventDispatcher,
        scope: CoroutineScope,
    )

    /** Called when the event channel stops/destroys; tears down geofence monitoring. */
    fun onChannelStopped()

    /** Routes a geofence transition broadcast (delivered to the service) into the listener. */
    fun handleGeofenceIntent(intent: Intent)
}
