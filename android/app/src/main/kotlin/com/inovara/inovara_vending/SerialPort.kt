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

    /**
     * The native open always leaves the UART at 8N1. ICT bill acceptors only
     * accept 8E1, so parity has to be applied on the open descriptor or the
     * validator never sees the enable command and will not pull a note.
     */
    fun applyParity(fd: Int, parity: String) {
        try {
            val libcore = Class.forName("libcore.io.Libcore")
            val os = libcore.getField("os").get(null) ?: return
            val file = FileDescriptor()
            val field = FileDescriptor::class.java.getDeclaredField("descriptor")
            field.isAccessible = true
            field.setInt(file, fd)
            val getattr = os.javaClass.methods.firstOrNull { method ->
                method.name == "tcgetattr" && method.parameterTypes.size == 1
            } ?: return
            val termios = getattr.invoke(os, file) ?: return
            val cflagField = termios.javaClass.getField("c_cflag")
            val iflagField = termios.javaClass.getField("c_iflag")
            var flags = (cflagField.get(termios) as Number).toInt()
            flags = flags and PARENB.inv() and PARODD.inv()
            when (parity.lowercase()) {
                "even" -> flags = flags or PARENB
                "odd" -> flags = flags or PARENB or PARODD
            }
            cflagField.setInt(termios, flags)
            if (parity.lowercase() == "even" || parity.lowercase() == "odd") {
                val input = (iflagField.get(termios) as Number).toInt() or INPCK
                iflagField.setInt(termios, input)
            }
            val setattr = os.javaClass.methods.firstOrNull { method ->
                method.name == "tcsetattr" && method.parameterTypes.size == 3
            } ?: return
            setattr.invoke(os, file, 0, termios)
        } catch (_: Exception) {
        }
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

    // Linux generic termios bits. Same on the tablet's ARM Android.
    private const val PARENB = 0x100
    private const val PARODD = 0x200
    private const val INPCK = 0x10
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
