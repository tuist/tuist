package dev.tuist.gradle.coverage;

import java.io.File;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.Collections;
import java.util.HashSet;
import java.util.Set;

import org.junit.platform.engine.FilterResult;
import org.junit.platform.engine.TestDescriptor;
import org.junit.platform.engine.TestSource;
import org.junit.platform.engine.support.descriptor.MethodSource;
import org.junit.platform.launcher.PostDiscoveryFilter;

/**
 * Leaves out the tests Tuist's coverage-based test selection skipped, each by its class and its
 * name as Gradle reports them (`works()`), so a skipped test never takes another test of the same
 * method name with it, such as a parameterized overload, as a Gradle method filter would.
 *
 * <p>The JUnit Platform loads it as a service. Without the system property, or when the file
 * can't be read, it leaves every test in.
 */
public final class TuistSelectionFilter implements PostDiscoveryFilter {
    static final String FILE_PROPERTY = "tuist.selection.skipped";

    private final Set<String> skipped = load();

    @Override
    public FilterResult apply(TestDescriptor descriptor) {
        if (skipped.isEmpty() || !descriptor.isTest()) return FilterResult.included(null);
        TestSource source = descriptor.getSource().orElse(null);
        if (!(source instanceof MethodSource)) return FilterResult.included(null);
        String key = ((MethodSource) source).getClassName() + "\t" + descriptor.getLegacyReportingName();
        return skipped.contains(key)
            ? FilterResult.excluded("Tuist coverage-based test selection skipped it")
            : FilterResult.included(null);
    }

    // One `Class<TAB>name` per line.
    private static Set<String> load() {
        String path = System.getProperty(FILE_PROPERTY);
        if (path == null || path.isEmpty()) return Collections.emptySet();
        try {
            return new HashSet<String>(Files.readAllLines(new File(path).toPath(), StandardCharsets.UTF_8));
        } catch (Exception error) {
            return Collections.emptySet();
        }
    }
}
