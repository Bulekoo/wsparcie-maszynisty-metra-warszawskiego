package com.wsparciemaszynisty.maszynista_metra

import android.Manifest
import android.annotation.SuppressLint
import android.content.Context
import android.content.pm.PackageManager
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Build
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.os.SystemClock
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.util.IdentityHashMap
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.abs
import kotlin.math.log10
import kotlin.math.max
import kotlin.math.sqrt

/**
 * Rejestrator WSZYSTKICH czujników telefonu do badania wykrywania odjazdu
 * (patrz lib/services/sensor_recorder_service.dart). sensors_plus daje tylko
 * 5 czujników (akcelerometr, przysp. liniowe, żyroskop, magnetometr,
 * barometr) — tu bierzemy całą listę z SensorManager (światło, zbliżeniowy,
 * wektor obrotu, grawitacja, wersje nieskalibrowane, krokomierz, temperatura,
 * wilgotność… — cokolwiek dany model ma) plus poziom dźwięku z mikrofonu.
 *
 * Dźwięk: liczymy WYŁĄCZNIE poziomy (RMS/szczyt w dBFS, pasmo niskie/wysokie,
 * przejścia przez zero) w oknach 100 ms — surowe próbki nie opuszczają tej
 * klasy, nic nie jest nagrywane ani zapisywane jako audio.
 *
 * Trzy kanały:
 *  - MethodChannel "wsparcie/sensor_recorder": listSensors
 *  - EventChannel ".../sensors": paczki co 250 ms, każda pozycja to
 *    Float64List [indeksCzujnika, czasEpochMs, wartości…]
 *  - EventChannel ".../audio": Float64List [czasEpochMs, rmsDb, peakDb,
 *    lowDb, highDb, zcr] co 100 ms
 */
class SensorRecorderChannels(private val context: Context, messenger: BinaryMessenger) {
    private val sensorManager = context.getSystemService(Context.SENSOR_SERVICE) as SensorManager
    private val mainHandler = Handler(Looper.getMainLooper())

    private val methodChannel = MethodChannel(messenger, "wsparcie/sensor_recorder")
    private val sensorChannel = EventChannel(messenger, "wsparcie/sensor_recorder/sensors")
    private val audioChannel = EventChannel(messenger, "wsparcie/sensor_recorder/audio")

    /**
     * Bez czujników jednorazowych (np. significant motion — wymagają
     * TriggerEventListener) i bez wariantów "wake-up", jeśli istnieje zwykły
     * czujnik tego samego typu: duplikowałyby dane i budziły procesor.
     */
    private val sensors: List<Sensor> = run {
        val all = sensorManager.getSensorList(Sensor.TYPE_ALL)
            .filter { it.reportingMode != Sensor.REPORTING_MODE_ONE_SHOT }
        val typesWithNonWakeUp = all.filter { !it.isWakeUpSensor }.map { it.type }.toSet()
        all.filter { !it.isWakeUpSensor || it.type !in typesWithNonWakeUp }
    }

    private val sensorIndex = IdentityHashMap<Sensor, Int>().apply {
        sensors.forEachIndexed { i, s -> put(s, i) }
    }

    // --- czujniki ---
    private var sensorThread: HandlerThread? = null
    private var sensorListener: SensorEventListener? = null
    private var sensorSink: EventChannel.EventSink? = null
    private val pendingLock = Any()
    private var pending = ArrayList<DoubleArray>()
    private val flushRunnable = object : Runnable {
        override fun run() {
            val batch: ArrayList<DoubleArray>
            synchronized(pendingLock) {
                batch = pending
                pending = ArrayList()
            }
            if (batch.isNotEmpty()) sensorSink?.success(batch)
            mainHandler.postDelayed(this, FLUSH_EVERY_MS)
        }
    }

    // --- mikrofon ---
    // Osobna flaga na każdą sesję — wątek z poprzedniej sesji, który nie
    // zdążył się zakończyć, nie zostanie "wskrzeszony" przez nowy start.
    private var audioRunning: AtomicBoolean? = null
    private var audioThread: Thread? = null

    init {
        methodChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "listSensors" -> result.success(describeSensors())
                else -> result.notImplemented()
            }
        }
        sensorChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink) =
                startSensors(arguments as? Map<*, *>, events)

            override fun onCancel(arguments: Any?) = stopSensors()
        })
        audioChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink) = startAudio(events)
            override fun onCancel(arguments: Any?) = stopAudio()
        })
    }

    private fun describeSensors(): List<Map<String, Any?>> = sensors.mapIndexed { i, s ->
        mapOf(
            "index" to i,
            "type" to s.type,
            "stringType" to s.stringType,
            "name" to s.name,
            "vendor" to s.vendor,
            "version" to s.version,
            "maxRange" to s.maximumRange.toDouble(),
            "resolution" to s.resolution.toDouble(),
            "power" to s.power.toDouble(),
            "minDelayUs" to s.minDelay,
            "maxDelayUs" to s.maxDelay,
            "reportingMode" to s.reportingMode,
            "wakeUp" to s.isWakeUpSensor,
        )
    }

    private fun startSensors(args: Map<*, *>?, events: EventChannel.EventSink) {
        stopSensors()
        val fastPeriodMs = (args?.get("fastPeriodMs") as? Number)?.toLong() ?: 40L
        val slowPeriodMs = (args?.get("slowPeriodMs") as? Number)?.toLong() ?: 100L
        sensorSink = events

        val thread = HandlerThread("sensor-recorder").apply { start() }
        sensorThread = thread
        val handler = Handler(thread.looper)
        val lastEmitNs = LongArray(sensors.size) { Long.MIN_VALUE / 2 }
        val wallAtStartMs = System.currentTimeMillis()
        val elapsedAtStartNs = SystemClock.elapsedRealtimeNanos()

        val listener = object : SensorEventListener {
            override fun onSensorChanged(e: SensorEvent) {
                val idx = sensorIndex[e.sensor] ?: return
                val fast = e.sensor.type in FAST_TYPES
                val minGapNs = (if (fast) fastPeriodMs else slowPeriodMs) * 1_000_000L
                // Ograniczamy tylko czujniki ciągłe — "on change" (światło,
                // zbliżeniowy, krokomierz) i tak odzywają się rzadko, a każda
                // ich zmiana jest informacją.
                if (e.sensor.reportingMode == Sensor.REPORTING_MODE_CONTINUOUS &&
                    // ¾ okresu: przy dostawie dokładnie co okres jitter
                    // inaczej odrzucałby co drugą próbkę.
                    e.timestamp - lastEmitNs[idx] < minGapNs * 3 / 4
                ) return
                lastEmitNs[idx] = e.timestamp

                // Znacznik czasu zdarzenia to zwykle elapsedRealtimeNanos —
                // przeliczamy na czas ścienny. Starsze/egzotyczne urządzenia
                // mają inną bazę; wtedy bierzemy czas odbioru.
                val nowElapsed = SystemClock.elapsedRealtimeNanos()
                val wallMs = if (abs(nowElapsed - e.timestamp) < 10_000_000_000L) {
                    wallAtStartMs + (e.timestamp - elapsedAtStartNs) / 1_000_000.0
                } else {
                    System.currentTimeMillis().toDouble()
                }

                val row = DoubleArray(2 + e.values.size)
                row[0] = idx.toDouble()
                row[1] = wallMs
                for (i in e.values.indices) row[2 + i] = e.values[i].toDouble()
                synchronized(pendingLock) { pending.add(row) }
            }

            override fun onAccuracyChanged(sensor: Sensor, accuracy: Int) {}
        }
        sensorListener = listener

        val registered = sensors.map { s ->
            val periodUs = ((if (s.type in FAST_TYPES) fastPeriodMs else slowPeriodMs) * 1000L).toInt()
            try {
                sensorManager.registerListener(listener, s, periodUs, handler)
            } catch (ignored: Exception) {
                false
            }
        }
        // Pierwsze zdarzenie strumienia: które czujniki faktycznie ruszyły
        // (np. tętno bez zgody BODY_SENSORS po cichu odmawia).
        events.success(mapOf("registered" to registered))
        mainHandler.postDelayed(flushRunnable, FLUSH_EVERY_MS)
    }

    private fun stopSensors() {
        mainHandler.removeCallbacks(flushRunnable)
        sensorListener?.let { sensorManager.unregisterListener(it) }
        sensorListener = null
        sensorThread?.quitSafely()
        sensorThread = null
        synchronized(pendingLock) { pending = ArrayList() }
        sensorSink = null
    }

    @SuppressLint("MissingPermission")
    private fun startAudio(events: EventChannel.EventSink) {
        stopAudio()
        if (context.checkCallingOrSelfPermission(Manifest.permission.RECORD_AUDIO) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            events.error("NO_PERMISSION", "Brak zgody na mikrofon", null)
            return
        }
        val minBuf = AudioRecord.getMinBufferSize(
            SAMPLE_RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT,
        )
        if (minBuf <= 0) {
            events.error("NO_AUDIO", "Mikrofon niedostępny", null)
            return
        }
        val record = try {
            AudioRecord(
                MediaRecorder.AudioSource.MIC,
                SAMPLE_RATE,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                max(minBuf, WINDOW_SAMPLES * 2 * 4),
            )
        } catch (e: Exception) {
            events.error("NO_AUDIO", e.message, null)
            return
        }
        if (record.state != AudioRecord.STATE_INITIALIZED) {
            record.release()
            events.error("NO_AUDIO", "Nie udało się uruchomić mikrofonu", null)
            return
        }

        val running = AtomicBoolean(true)
        audioRunning = running
        audioThread = Thread {
            val buf = ShortArray(WINDOW_SAMPLES)
            // Filtry pierwszego rzędu: ~250 Hz (dolnoprzepustowy) i ~2 kHz
            // (górnoprzepustowy jako x − LP2k) — tanie przybliżenie podziału
            // na dudnienie/silnik i piski/sygnał drzwi.
            val aLow = alpha(250.0)
            val aHigh = alpha(2000.0)
            var lp250 = 0.0
            var lp2k = 0.0
            fun fail(message: String) {
                // Tylko jeśli sesja nie została już zatrzymana z Darta.
                if (running.getAndSet(false)) {
                    mainHandler.post { events.error("NO_AUDIO", message, null) }
                }
            }
            try {
                record.startRecording()
                if (record.recordingState != AudioRecord.RECORDSTATE_RECORDING) {
                    fail("Mikrofon zajęty przez inną aplikację")
                }
                while (running.get()) {
                    var read = 0
                    while (read < WINDOW_SAMPLES && running.get()) {
                        val n = record.read(buf, read, WINDOW_SAMPLES - read)
                        if (n < 0) {
                            // Kody błędów (np. ERROR_DEAD_OBJECT) — read nie
                            // rzuca wyjątku; bez wyjścia pętla kręciłaby się na
                            // 100% CPU do końca służby.
                            fail("Błąd odczytu mikrofonu ($n)")
                            break
                        }
                        if (n == 0) break
                        read += n
                    }
                    if (read <= 0) continue
                    var sumSq = 0.0
                    var sumLow = 0.0
                    var sumHigh = 0.0
                    var peak = 0.0
                    var zc = 0
                    var prev = 0.0
                    for (i in 0 until read) {
                        val x = buf[i] / 32768.0
                        sumSq += x * x
                        if (abs(x) > peak) peak = abs(x)
                        lp250 += aLow * (x - lp250)
                        lp2k += aHigh * (x - lp2k)
                        val hp = x - lp2k
                        sumLow += lp250 * lp250
                        sumHigh += hp * hp
                        if (i > 0 && (x >= 0) != (prev >= 0)) zc++
                        prev = x
                    }
                    val row = doubleArrayOf(
                        System.currentTimeMillis().toDouble(),
                        db(sqrt(sumSq / read)),
                        db(peak),
                        db(sqrt(sumLow / read)),
                        db(sqrt(sumHigh / read)),
                        zc.toDouble() / read,
                    )
                    mainHandler.post { if (running.get()) events.success(row) }
                }
            } catch (e: Exception) {
                // Mikrofon zajęty (np. rozmowa telefoniczna) — reszta czujników
                // nagrywa się dalej.
                fail("Mikrofon przerwany: ${e.message}")
            } finally {
                try {
                    record.stop()
                } catch (ignored: Exception) {
                }
                record.release()
            }
        }.apply {
            name = "sensor-recorder-audio"
            start()
        }
    }

    private fun stopAudio() {
        audioRunning?.set(false)
        audioRunning = null
        // Wątek sam zwolni mikrofon po bieżącym oknie 100 ms — nie blokujemy
        // na nim wątku UI.
        audioThread = null
    }

    fun dispose() {
        stopSensors()
        stopAudio()
        methodChannel.setMethodCallHandler(null)
        sensorChannel.setStreamHandler(null)
        audioChannel.setStreamHandler(null)
    }

    private fun alpha(cutoffHz: Double): Double {
        val dt = 1.0 / SAMPLE_RATE
        val rc = 1.0 / (2 * Math.PI * cutoffHz)
        return dt / (rc + dt)
    }

    private fun db(v: Double) = if (v <= 1e-9) -180.0 else 20 * log10(v)

    companion object {
        private const val FLUSH_EVERY_MS = 250L
        private const val SAMPLE_RATE = 16000
        private const val WINDOW_SAMPLES = SAMPLE_RATE / 10 // 100 ms

        /** Czujniki ruchu próbkowane gęściej (domyślnie 25 Hz), reszta 10 Hz. */
        private val FAST_TYPES: Set<Int> = buildSet {
            add(Sensor.TYPE_ACCELEROMETER)
            add(Sensor.TYPE_GYROSCOPE)
            add(Sensor.TYPE_LINEAR_ACCELERATION)
            add(Sensor.TYPE_GYROSCOPE_UNCALIBRATED)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) add(Sensor.TYPE_ACCELEROMETER_UNCALIBRATED)
        }
    }
}
