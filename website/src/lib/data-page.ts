import type { FaqItem } from './faq';

// Copy for /data/. Every store below was started on Noodle and answered a request.

export const dataFacts = [
  { title: 'Start with data you know', text: 'Connect to a running database in Noodle, open a SQLite file or import connection settings from DataGrip or DBeaver. You can also try a sample project.' },
  { title: 'Search tables and save results', text: 'Find a table by name or run a read-only query. Copy one row or the result with headings. Save CSV includes all returned rows, even when one is selected.' },
  { title: 'Ask Apple Intelligence', text: 'In table chat, choose “On this Mac” to count rows, total a column or find an average. Review the calculation before you run it. Requires Apple Intelligence on this Mac.' },
  { title: 'Check the chart', text: 'Edit a suggested question or follow-up before sending it to Claude. Check the metric, dates, grouping and filters underneath the question. On SQL databases, use Copy SQL to inspect the query.' },
  { title: 'Review a question before sending', text: 'Preview what’s sent shows your question, table and column details and sample values that may go to Anthropic. Noodle does not include query result rows in that request.' },
  { title: 'Use a read-only login', text: 'Noodle limits queries to reads. Database engines enforce different safeguards, and server functions can have side effects. Give the connection only the permissions it needs.' },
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
  {
    q: 'Which databases can I connect?',
    a: 'PostgreSQL, MySQL, MariaDB, SQL Server, ClickHouse, SQLite, MongoDB, DynamoDB, Elasticsearch and OpenSearch. Redis, S3 and RabbitMQ have more limited views. For example, Noodle counts RabbitMQ messages without reading them.',
    link: { href: '/docs/models/data/#limits', label: 'Supported versions and limits' },
  },
  {
    q: 'Do I need an API key?',
    a: 'Browsing, read-only SQL and built-in charts work without AI. The On this Mac option uses Apple Intelligence without an API key. Claude requires an Anthropic key and may incur charges.',
  },
  {
    q: 'Does a database question leave my Mac?',
    a: 'With On this Mac enabled in table chat, Apple Intelligence uses the question and table and column names locally. If you run the calculation, the query goes to your connected database. Claude is a separate option that sends information to Anthropic.',
    link: { href: '/docs/models/data/#on-this-mac', label: 'How local calculations work' },
  },
  {
    q: 'Can an answer be wrong?',
    a: 'Yes. Claude can pick the wrong measure or date range. Noodle checks the plan against the schema and builds the query. Check the choices and the source data before relying on the answer.',
  },
  {
    q: 'Does Noodle set up an SSH tunnel?',
    a: 'No. Noodle connects directly. Check the TLS settings for your database before connecting to a remote server.',
    link: { href: '/docs/models/data/#connect', label: 'Connection options' },
  },
];
