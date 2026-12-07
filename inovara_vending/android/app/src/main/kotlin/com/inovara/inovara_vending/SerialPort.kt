package com.inovara.inovara_vending

import java.io.File
import java.io.FileDescriptor
import java.io.FileInputStream
import java.io.FileOutputStream

internal object SerialPort {
    private var loaded = false

    fun openPort(path: String, baudrate: Int): FileDescriptor? {
        ensureLibrary()
        return open(path, baudrate)
    }

    fun readError(): String {
        ensureLibrary()
        return lastError()
    }

    fun flush(fd: Int) {
        // Prefer libc tcflush through reflection so we stay compatible with API 21.
        try {
            val libcore = Class.forName("libcore.io.Libcore")
            val os = libcore.getField("os").get(null)
            val method = os.javaClass.methods.firstOrNull { candidate ->
                candidate.name == "tcflush" && candidate.parameterTypes.size == 2
            } ?: return
            val file = FileDescriptor()
            val field = FileDescriptor::class.java.getDeclaredField("descriptor")
            field.isAccessible = true
            field.setInt(file, fd)
            method.invoke(os, file, 2) // TCIOFLUSH = 2
        } catch (_: Exception) {
        }
    }

    private fun ensureLibrary() {
        if (!loaded) {
            System.loadLibrary("serial_port")
            loaded = true
        }
    }

    private external fun open(path: String, baudrate: Int): FileDescriptor?
    private external fun lastError(): String
    external fun closeNative(fd: Int)

    fun listPorts(): List<String> {
        val found = File("/dev").list()?.filter { name ->
            name.startsWith("ttyS") ||
                name.startsWith("ttyUSB") ||
                name.startsWith("ttyHSL") ||
                name.startsWith("ttyAMA")
        }?.sorted()?.map { "/dev/$it" } ?: emptyList()
        if (found.isNotEmpty()) {
            return found
        }
        return listOf("/dev/ttyS1", "/dev/ttyS3", "/dev/ttyS4")
    }

    fun allowRootAccess(path: String) {
        val command = "chmod 666 $path /dev/ttyS0 /dev/ttyS1 /dev/ttyS2 /dev/ttyS3 /dev/ttyS4 /dev/ttyUSB0 /dev/ttyUSB1"
        for (binary in listOf("/system/xbin/su", "/system/bin/su", "su")) {
            if (runAsRoot(binary, command)) {
                return
            }
        }
    }

    /**
     * Best-effort line settings for bill acceptors.
     * ICT needs 8E1; MDB232 boards usually need 8N1.
     */
    fun configureLine(path: String, baud: Int, parity: String) {
        val parityFlags = when (parity.lowercase()) {
            "even" -> "cs8 parenb -parodd -cstopb"
            "odd" -> "cs8 parenb parodd -cstopb"
            else -> "cs8 -parenb -cstopb"
        }
        val command =
            "chmod 666 $path; " +
                "(stty -F $path $baud $parityFlags raw -echo -ixon -ixoff || " +
                "busybox stty -F $path $baud $parityFlags raw -echo || true)"
        for (binary in listOf("/system/xbin/su", "/system/bin/su", "su")) {
            if (runAsRoot(binary, command)) {
                return
            }
        }
    }

    private fun runAsRoot(binary: String, command: String): Boolean {
        if (runSu(binary, arrayOf(binary, "-c", command))) {
            return true
        }
        return try {
            val process = ProcessBuilder(binary).redirectErrorStream(true).start()
            process.outputStream.bufferedWriter().use { writer ->
                writer.write(command)
                writer.write("\nexit\n")
                writer.flush()
            }
            waitFor(process)
        } catch (_: Exception) {
            false
        }
    }

    private fun runSu(binary: String, command: Array<String>): Boolean {
        if (binary.isEmpty()) {
            return false
        }
        return try {
            val process = ProcessBuilder(*command).redirectErrorStream(true).start()
            waitFor(process)
        } catch (_: Exception) {
            false
        }
    }

    private fun waitFor(process: Process): Boolean {
        val waiter = Thread {
            try {
                process.waitFor()
            } catch (_: InterruptedException) {
            }
        }
        waiter.isDaemon = true
        waiter.start()
        waiter.join(4000)
        if (waiter.isAlive) {
            process.destroy()
            return false
        }
        return try {
            process.exitValue() == 0
        } catch (_: IllegalThreadStateException) {
            false
        }
    }
}

internal class OpenSerial(val input: FileInputStream, val output: FileOutputStream, val fd: Int) {
    fun close() {
        try {
            input.close()
        } catch (_: Exception) {
        }
        try {
            output.close()
        } catch (_: Exception) {
        }
        SerialPort.closeNative(fd)
    }
}
