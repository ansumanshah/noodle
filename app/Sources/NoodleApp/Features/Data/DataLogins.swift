/// Logins that can only read, where that takes more than a line.
enum DataLogins {
    static let s3 = """
        { "Version": "2012-10-17",
          "Statement": [{ "Effect": "Allow", "Action": ["s3:ListAllMyBuckets", "s3:ListBucket"], "Resource": "arn:aws:s3:::*" }] }
        """
    static let rabbit = """
        rabbitmqctl add_user noodle_reader 'choose-a-password'
        rabbitmqctl set_user_tags noodle_reader monitoring
        rabbitmqctl set_permissions noodle_reader '' '' ''
        """
    static let elasticsearch = """
        POST /_security/role/noodle_reader
        { "indices": [{ "names": ["*"], "privileges": ["read", "view_index_metadata"] }] }

        POST /_security/user/noodle_reader
        { "password": "choose-a-password", "roles": ["noodle_reader"] }
        """
    static let openSearch = """
        PUT /_plugins/_security/api/roles/noodle_reader
        { "cluster_permissions": ["cluster_composite_ops_ro"], "index_permissions": [{ "index_patterns": ["*"], "allowed_actions": ["read", "indices:admin/resolve/index"] }] }

        PUT /_plugins/_security/api/internalusers/noodle_reader
        { "password": "choose-a-password", "opendistro_security_roles": ["noodle_reader"] }
        """
    static let dynamo = """
        {
          "Version": "2012-10-17",
          "Statement": [{ "Effect": "Allow", "Action": ["dynamodb:ListTables", "dynamodb:DescribeTable", "dynamodb:Scan"], "Resource": "*" }]
        }
        """

    static func sqlServer(_ database: String) -> String {
        """
        CREATE LOGIN noodle_reader WITH PASSWORD = 'Choose-a-password-1';
        USE [\(database.isEmpty ? "your-database" : database.replacingOccurrences(of: "]", with: "]]"))];
        CREATE USER noodle_reader FOR LOGIN noodle_reader;
        ALTER ROLE db_datareader ADD MEMBER noodle_reader;
        """
    }
}
