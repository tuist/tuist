package dev.tuist.gradle;

import java.io.ByteArrayInputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import org.gradle.caching.BuildCacheEntryWriter;

// Java rather than Kotlin: getInputStream() is abstract from Gradle 9.7 on and absent before, and builds that include
// this plugin from source (examples/gradle) compile its tests against older Gradle APIs. Kotlin requires `override`
// on the first and rejects it on the second; Java accepts the method without @Override on both.
class TestBuildCacheEntryWriter implements BuildCacheEntryWriter {
    private final byte[] content;
    private int writeCount = 0;

    TestBuildCacheEntryWriter(String content) {
        this(content.getBytes(StandardCharsets.UTF_8));
    }

    TestBuildCacheEntryWriter(byte[] content) {
        this.content = content;
    }

    int getWriteCount() {
        return writeCount;
    }

    @Override
    public void writeTo(OutputStream output) throws IOException {
        writeCount++;
        output.write(content);
    }

    @Override
    public long getSize() {
        return content.length;
    }

    public InputStream getInputStream() {
        return new ByteArrayInputStream(content);
    }
}
