import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import com.mongodb.client.MongoClients;
import java.sql.DriverManager;
import java.util.Arrays;
import org.bson.Document;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.Disabled;
import org.junit.jupiter.api.Test;
import org.testcontainers.DockerClientFactory;
import org.testcontainers.containers.GenericContainer;
import org.testcontainers.localstack.LocalStackContainer;
import org.testcontainers.mongodb.MongoDBContainer;
import org.testcontainers.postgresql.PostgreSQLContainer;
import software.amazon.awssdk.auth.credentials.AwsBasicCredentials;
import software.amazon.awssdk.auth.credentials.StaticCredentialsProvider;
import software.amazon.awssdk.core.sync.RequestBody;
import software.amazon.awssdk.regions.Region;
import software.amazon.awssdk.services.s3.S3Client;

/** Containers are left running on purpose: Ryuk must remove them once this JVM exits. */
class NoodleTest {
    static <T extends GenericContainer<?>> T start(String name, T container) {
        long began = System.nanoTime();
        container.start();
        System.out.printf("TIMING java %s %.1fs port=%d%n", name, (System.nanoTime() - began) / 1e9, container.getFirstMappedPort());
        return container;
    }

    @Test
    void postgres() throws Exception {
        var pg = start("postgres", new PostgreSQLContainer("postgres:17-alpine"));
        try (var conn = DriverManager.getConnection(pg.getJdbcUrl(), pg.getUsername(), pg.getPassword());
             var rows = conn.createStatement().executeQuery("select 40 + 2")) {
            assertTrue(rows.next());
            assertEquals(42, rows.getInt(1));
        }
    }

    @Test
    @Disabled("mongod stalls during startup when Testcontainers for Java starts it on Noodle; known issue")
    void mongodb() {
        var mongo = start("mongodb", new MongoDBContainer("mongo:8"));
        try (var client = MongoClients.create(mongo.getConnectionString())) {
            var items = client.getDatabase("e2e").getCollection("items");
            items.insertOne(new Document("n", 7));
            assertEquals(1, items.countDocuments(new Document("n", 7)));
        }
    }

    @Test
    void localstack() {
        var stack = start("localstack", new LocalStackContainer("localstack/localstack:4.14.0").withServices("s3"));
        var credentials = StaticCredentialsProvider.create(AwsBasicCredentials.create(stack.getAccessKey(), stack.getSecretKey()));
        try (var s3 = S3Client.builder().endpointOverride(stack.getEndpoint()).credentialsProvider(credentials)
                .region(Region.of(stack.getRegion())).forcePathStyle(true).build()) {
            s3.createBucket(b -> b.bucket("e2e"));
            s3.putObject(b -> b.bucket("e2e").key("k"), RequestBody.fromString("hi"));
            assertEquals("hi", s3.getObjectAsBytes(b -> b.bucket("e2e").key("k")).asUtf8String());
        }
    }

    @AfterAll
    static void ryukIsRunning() {
        var running = DockerClientFactory.instance().client().listContainersCmd().exec();
        assertTrue(running.stream().anyMatch(c -> c.getImage().contains("ryuk")),
                "Ryuk is not running: " + Arrays.toString(running.stream().map(c -> c.getImage()).toArray()));
    }
}
