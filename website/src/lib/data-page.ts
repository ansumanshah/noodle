import type { FaqItem } from './faq';

// Copy for /data/. Every store below was started on Noodle and answered a request.

export const dataFacts = [
  { title: 'Every answer is one sentence', text: 'New users, week by week, split by platform, not staff. That line is the whole question. Click a word to change it and the database answers again, without asking Claude.' },
  { title: 'Your rows stay on your Mac', text: 'Claude gets your question, table and column names, and some common values such as plan names. It never gets rows or results. You can read exactly what it is told.' },
  { title: 'It cannot change your data', text: 'Noodle only sends requests that read, and SQL databases are told to refuse anything else. A question stops after 20 seconds.' },
  { title: 'Charts before you ask', text: 'New users, active people and a breakdown appear as soon as you connect. No key needed for those.' },
  { title: 'One click for a local database', text: 'A Postgres, MySQL, MariaDB, ClickHouse, MongoDB or Elasticsearch container running in Noodle shows up with a Connect button. No address to look up.' },
  { title: 'Nothing to connect yet?', text: 'Try Sample Data starts a made-up to-do app with 2,000 people in it.' },
];

export const stores = [
  { name: 'PostgreSQL', kind: 'Database. Ask it questions in Noodle.', image: 'postgres:17-alpine' },
  { name: 'Redis', kind: 'Cache and key-value store', image: 'redis:8-alpine' },
  { name: 'Valkey', kind: 'Cache and key-value store', image: 'valkey/valkey:9-alpine' },
  { name: 'MinIO', kind: 'S3-compatible file storage', image: 'cgr.dev/chainguard/minio' },
  { name: 'RustFS', kind: 'S3-compatible file storage', image: 'rustfs/rustfs' },
  { name: 'MySQL', kind: 'Database. Ask it questions in Noodle.', image: 'mysql:8.4' },
  { name: 'MariaDB', kind: 'Database. Ask it questions in Noodle.', image: 'mariadb:11' },
  { name: 'MongoDB', kind: 'Document database. Ask it questions in Noodle.', image: 'mongo:8' },
  { name: 'DynamoDB Local', kind: 'AWS\'s DynamoDB for development. Ask it questions in Noodle.', image: 'amazon/dynamodb-local' },
  { name: 'ClickHouse', kind: 'Analytics database. Ask it questions in Noodle.', image: 'clickhouse/clickhouse-server' },
  { name: 'pgvector', kind: 'Postgres with vector search', image: 'pgvector/pgvector:pg17' },
  { name: 'Qdrant', kind: 'Vector search', image: 'qdrant/qdrant' },
  { name: 'OpenSearch', kind: 'Search and logs. Ask it questions in Noodle.', image: 'opensearchproject/opensearch:3' },
  { name: 'Meilisearch', kind: 'Text search', image: 'getmeili/meilisearch' },
  { name: 'RabbitMQ', kind: 'Message queue', image: 'rabbitmq:4-alpine' },
  { name: 'EMQX', kind: 'MQTT broker', image: 'emqx/emqx' },
  { name: 'Mosquitto', kind: 'MQTT broker', image: 'eclipse-mosquitto:2' },
  { name: 'NATS', kind: 'Messaging', image: 'nats:2-alpine' },
  { name: 'Memcached', kind: 'Cache', image: 'memcached:1-alpine' },
];

export const dataFaq: FaqItem[] = [
  { q: 'Which databases can I ask?', a: 'PostgreSQL, MySQL, MariaDB, ClickHouse, MongoDB, DynamoDB, Elasticsearch and OpenSearch, on this Mac or hosted, and SQLite files. The other stores on this page run as containers, and you use them with their own tools.' },
  { q: 'What do I need?', a: 'Your own Anthropic API key for questions. Anthropic charges it for each one. Charts, changed words and a question you repeat before quitting Noodle that day do not use it.' },
  { q: 'Can it be wrong?', a: 'Yes. Claude picks what to count and can misread a question. Noodle writes the SQL itself and shows the choices in plain words, so check the sentence before you trust the number. For SQL databases, Copy SQL gives you the query.' },
  { q: 'Is there SSH?', a: 'Not yet. Noodle connects directly, with TLS checked for a database that is not on this Mac.' },
];
