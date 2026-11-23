package com.wsparciemaszynisty.maszynista_metra

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Spis czujników widzianych przez system — patrz
        // lib/services/device_sensors_service.dart. sensors_plus potrafi
        // tylko powiedzieć „NO_SENSOR" dla pojedynczego typu, a do wyboru
        // źródła przyspieszenia liniowego (i do ekranu „Czujniki urządzenia")
        // trzeba wiedzieć, czy urządzenie ma żyroskop.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, DEVICE_SENSORS_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "listSensors" -> result.success(listSensors())
                    else -> result.notImplemented()
                }
            }
    }

    private fun listSensors(): Map<String, Any?> {
        val manager = getSystemService(Context.SENSOR_SERVICE) as? SensorManager
        val sensors = manager?.getSensorList(Sensor.TYPE_ALL) ?: emptyList()
        // sensors_plus otwiera czujnik przez getDefaultSensor(typ) — tylko
        // typy, dla których ten zwraca coś niepustego, są dla niego
        // „dostępne" (sama obecność na liście, np. wersji wake-up, nie
        // wystarcza).
        val defaultTypes = sensors.map { it.type }.distinct()
            .filter { manager?.getDefaultSensor(it) != null }
        return mapOf(
            "manufacturer" to Build.MANUFACTURER,
            "model" to Build.MODEL,
            "androidRelease" to Build.VERSION.RELEASE,
            "sdkInt" to Build.VERSION.SDK_INT,
            "defaultTypes" to defaultTypes,
            "sensors" to sensors.map { s ->
                mapOf(
                    "type" to s.type,
                    "stringType" to s.stringType,
                    "name" to s.name,
                    "vendor" to s.vendor,
                    "version" to s.version,
                    "minDelayUs" to s.minDelay,
                    "maxRange" to s.maximumRange.toDouble(),
                    "resolution" to s.resolution.toDouble(),
                    "isWakeUp" to s.isWakeUpSensor,
                )
            },
        )
    }

    companion object {
        private const val DEVICE_SENSORS_CHANNEL = "maszynista_metra/device_sensors"
    }
}
