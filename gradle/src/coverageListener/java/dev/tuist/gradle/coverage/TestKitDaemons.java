package dev.tuist.gradle.coverage;

import java.io.BufferedInputStream;
import java.io.BufferedOutputStream;
import java.io.ByteArrayOutputStream;
import java.io.DataInputStream;
import java.io.DataOutputStream;
import java.io.EOFException;
import java.io.IOException;
import java.net.InetAddress;
import java.net.ServerSocket;
import java.net.Socket;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.CopyOnWriteArrayList;

/**
 * Gives the Gradle daemons that Gradle TestKit starts from a test JVM the JaCoCo agent, and takes
 * their probes at each of the listener's boundaries, so what a test's TestKit builds executed
 * counts as the test's own.
 *
 * <p>TestKit runs its builds in a separate daemon through the Tooling API, whose client in the test
 * JVM reads the daemon's JVM arguments from {@code org.gradle.jvmargs}, with this JVM's system
 * properties taking precedence over the build's {@code gradle.properties}. The daemon's agent runs
 * with {@code output=tcpclient} and connects back to a loopback port this class listens on; at each
 * boundary it is asked to dump and reset its probes, as JaCoCo's own dump client asks an agent.
 * Each daemon's arguments name the port and a session of their own, so a daemon serves only the
 * test JVM that started it, and a daemon that outlived an earlier JVM is never reused.
 *
 * <p>The property replaces a TestKit build's own {@code org.gradle.jvmargs}, so the Gradle plugin
 * doesn't start this for a test task whose tests set it for their builds; a task that sets the
 * property itself gets the agent appended to it. A runner given JVM arguments of its own replaces them all and runs
 * without the agent. Gradle before 9.7 refuses a TestKit build with a Java agent under the
 * configuration cache, so the Gradle plugin starts this only on 9.7 and later.
 */
final class TestKitDaemons {
    static final String JVM_ARGUMENTS_PROPERTY = "org.gradle.jvmargs";

    /** Gradle's own daemon defaults, which a set {@code org.gradle.jvmargs} replaces. */
    static final String GRADLE_DEFAULT_JVM_ARGUMENTS = "-Xmx512m -Xms256m -XX:MaxMetaspaceSize=384m -XX:+HeapDumpOnOutOfMemoryError";

    private static final int BLOCK_HEADER = 0x01;
    private static final int BLOCK_SESSION = 0x10;
    private static final int BLOCK_EXECUTION_DATA = 0x11;
    private static final int BLOCK_COMMAND_OK = 0x20;
    private static final int BLOCK_COMMAND_DUMP = 0x40;
    private static final int MAGIC = 0xC0C0;
    /** The execution data format of every JaCoCo release since 0.7.5. */
    private static final int FORMAT_VERSION = 0x1007;
    private static final long DUMP_TIMEOUT_MILLIS = 10_000;

    private final ServerSocket server;
    private final List<Connection> connections = new CopyOnWriteArrayList<Connection>();

    private TestKitDaemons(ServerSocket server) {
        this.server = server;
    }

    /**
     * Listens for the daemons' agents and points {@code org.gradle.jvmargs} at them, appending to a
     * value the test JVM already has. Null when this JVM's JaCoCo agent can't be found.
     */
    static TestKitDaemons start(List<String> jvmArguments) {
        String[] jacoco = jacocoArgument(jvmArguments);
        if (jacoco == null) return null;
        try {
            ServerSocket server = new ServerSocket(0, 50, InetAddress.getLoopbackAddress());
            final TestKitDaemons daemons = new TestKitDaemons(server);
            Thread accepting = new Thread(new Runnable() {
                @Override
                public void run() {
                    daemons.accept();
                }
            }, "tuist-coverage-testkit");
            accepting.setDaemon(true);
            accepting.start();
            String argument = quote(daemonAgent(jacoco[0], jacoco[1], server.getLocalPort(), UUID.randomUUID().toString()));
            String existing = System.getProperty(JVM_ARGUMENTS_PROPERTY);
            String base = existing == null || existing.trim().isEmpty() ? GRADLE_DEFAULT_JVM_ARGUMENTS : existing.trim();
            System.setProperty(JVM_ARGUMENTS_PROPERTY, base + " " + argument);
            return daemons;
        } catch (Throwable error) {
            return null;
        }
    }

    /**
     * This JVM's JaCoCo agent argument as its jar and its options, or null without one. The daemon
     * gets the same agent and options, such as the {@code includes} the Gradle plugin computed.
     */
    static String[] jacocoArgument(List<String> arguments) {
        for (String argument : arguments) {
            if (!argument.startsWith("-javaagent:")) continue;
            int jar = argument.indexOf(".jar=");
            String path = (jar < 0 ? argument : argument.substring(0, jar + 4)).substring("-javaagent:".length());
            if (!new java.io.File(path).getName().startsWith("jacocoagent")) continue;
            return new String[] {path, jar < 0 ? "" : argument.substring(jar + 5)};
        }
        return null;
    }

    /** The daemon's agent: this JVM's options, reporting to [port] instead of a file. */
    static String daemonAgent(String jar, String options, int port, String session) {
        StringBuilder result = new StringBuilder("-javaagent:").append(jar).append('=');
        for (String option : options.split(",")) {
            int equals = option.indexOf('=');
            if (equals < 0) continue;
            String key = option.substring(0, equals);
            if (key.equals("destfile") || key.equals("append") || key.equals("output") || key.equals("address")
                || key.equals("port") || key.equals("sessionid") || key.equals("jmx") || key.equals("dumponexit")) continue;
            result.append(option).append(',');
        }
        return result.append("output=tcpclient,address=127.0.0.1,port=").append(port)
            .append(",sessionid=").append(session).append(",dumponexit=true").toString();
    }

    /** Quoted for Gradle's argument splitter when the argument holds whitespace. */
    static String quote(String argument) {
        for (int i = 0; i < argument.length(); i++) {
            if (Character.isWhitespace(argument.charAt(i))) return "\"" + argument.replace("\"", "\\\"") + "\"";
        }
        return argument;
    }

    private void accept() {
        while (true) {
            try {
                Socket socket = server.accept();
                final Connection connection = new Connection(socket);
                connections.add(connection);
                Thread reading = new Thread(new Runnable() {
                    @Override
                    public void run() {
                        connection.read();
                    }
                }, "tuist-coverage-testkit-daemon");
                reading.setDaemon(true);
                reading.start();
            } catch (IOException error) {
                return;
            }
        }
    }

    boolean connected() {
        return !connections.isEmpty();
    }

    /**
     * The probes every daemon collected since the previous call, resetting them, as execution data;
     * empty when no daemon has any. A daemon that exited is drained once and forgotten.
     */
    byte[] collect() {
        ByteArrayOutputStream result = new ByteArrayOutputStream();
        for (Connection connection : connections) {
            byte[] data = connection.dump();
            if (data != null) result.write(data, 0, data.length);
            if (connection.isDrained()) connections.remove(connection);
        }
        return result.toByteArray();
    }

    /** One daemon's agent, which writes JaCoCo's remote control protocol to its socket. */
    private static final class Connection {
        private final Socket socket;
        private DataOutputStream output;
        private byte[] header;
        private final ByteArrayOutputStream pending = new ByteArrayOutputStream();
        private long requested;
        private long answered;
        private boolean closed;
        private boolean drained;

        Connection(Socket socket) {
            this.socket = socket;
        }

        void read() {
            try {
                // The agent reads this header before any command, and sends its own only with its
                // first reply, so commands can follow at once.
                DataOutputStream out = new DataOutputStream(new BufferedOutputStream(socket.getOutputStream()));
                out.writeByte(BLOCK_HEADER);
                out.writeChar(MAGIC);
                out.writeChar(FORMAT_VERSION);
                out.flush();
                synchronized (this) {
                    output = out;
                    notifyAll();
                }
                DataInputStream input = new DataInputStream(new BufferedInputStream(socket.getInputStream()));
                byte[] received = readHeader(input);
                synchronized (this) {
                    header = received;
                }
                while (true) {
                    int type;
                    try {
                        type = input.readUnsignedByte();
                    } catch (EOFException end) {
                        break;
                    }
                    if (type == BLOCK_COMMAND_OK) {
                        synchronized (this) {
                            answered++;
                            notifyAll();
                        }
                        continue;
                    }
                    byte[] block = readBlock(type, input);
                    synchronized (this) {
                        pending.write(block, 0, block.length);
                    }
                }
            } catch (IOException error) {
                // A broken connection loses only what the daemon had not sent.
            } finally {
                synchronized (this) {
                    closed = true;
                    notifyAll();
                }
                try {
                    socket.close();
                } catch (IOException ignored) {
                }
            }
        }

        synchronized byte[] dump() {
            long deadline = System.currentTimeMillis() + DUMP_TIMEOUT_MILLIS;
            try {
                while (output == null && !closed && System.currentTimeMillis() < deadline) wait(deadline - System.currentTimeMillis());
                if (output != null && !closed) {
                    output.writeByte(BLOCK_COMMAND_DUMP);
                    output.writeBoolean(true);
                    output.writeBoolean(true);
                    output.flush();
                    long expected = ++requested;
                    // Unanswered in time, the probes stay in the daemon and go with a later boundary.
                    while (answered < expected && !closed && System.currentTimeMillis() < deadline) wait(deadline - System.currentTimeMillis());
                }
            } catch (IOException error) {
                // The read side sees the connection close.
            } catch (InterruptedException interrupted) {
                Thread.currentThread().interrupt();
            }
            if (closed) drained = true;
            if (pending.size() == 0 || header == null) return null;
            ByteArrayOutputStream data = new ByteArrayOutputStream();
            data.write(header, 0, header.length);
            byte[] blocks = pending.toByteArray();
            data.write(blocks, 0, blocks.length);
            pending.reset();
            return data.toByteArray();
        }

        synchronized boolean isDrained() {
            return drained;
        }

        private static byte[] readHeader(DataInputStream input) throws IOException {
            if (input.readUnsignedByte() != BLOCK_HEADER || input.readChar() != MAGIC) throw new IOException("not a JaCoCo agent");
            char version = input.readChar();
            if (version != FORMAT_VERSION) throw new IOException("an agent of another execution data format");
            ByteArrayOutputStream bytes = new ByteArrayOutputStream();
            DataOutputStream out = new DataOutputStream(bytes);
            out.writeByte(BLOCK_HEADER);
            out.writeChar(MAGIC);
            out.writeChar(version);
            return bytes.toByteArray();
        }

        /** A block of execution data, copied as it was written, so the plugin reads it as a dump. */
        private static byte[] readBlock(int type, DataInputStream input) throws IOException {
            ByteArrayOutputStream bytes = new ByteArrayOutputStream();
            DataOutputStream out = new DataOutputStream(bytes);
            out.writeByte(type);
            switch (type) {
                case BLOCK_HEADER:
                    out.writeChar(input.readChar());
                    out.writeChar(input.readChar());
                    break;
                case BLOCK_SESSION:
                    out.writeUTF(input.readUTF());
                    out.writeLong(input.readLong());
                    out.writeLong(input.readLong());
                    break;
                case BLOCK_EXECUTION_DATA:
                    out.writeLong(input.readLong());
                    out.writeUTF(input.readUTF());
                    int length = 0;
                    int shift = 0;
                    while (true) {
                        int next = input.readUnsignedByte();
                        out.writeByte(next);
                        length |= (next & 0x7F) << shift;
                        if ((next & 0x80) == 0) break;
                        shift += 7;
                    }
                    byte[] probes = new byte[(length + 7) / 8];
                    input.readFully(probes);
                    out.write(probes);
                    break;
                default:
                    throw new IOException("unknown block type " + type);
            }
            return bytes.toByteArray();
        }
    }
}
