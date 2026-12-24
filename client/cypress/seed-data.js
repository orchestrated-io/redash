exports.seedData = [
  {
    route: "/setup",
    type: "form",
    data: {
      name: "Example Admin",
      email: "admin@redash.io",
      password: "password",
      org_name: "Redash",
    },
  },
  {
    route: "/login",
    type: "form",
    data: {
      email: "admin@redash.io",
      password: "password",
    },
  },
  {
    route: "/api/data_sources",
    type: "json",
    data: {
      name: "Test PostgreSQL",
      options: {
        dbname: "postgres",
        host: "postgres",
        port: 5432,
        sslmode: "prefer",
        user: "postgres",
      },
      type: "pg",
    },
  },
  // Data sources are not auto-linked to the default group; Cypress needs ACL rows for query APIs.
  {
    route: "/api/groups/1/data_sources",
    type: "json",
    data: {
      data_source_id: 1,
    },
  },
  {
    route: "/api/groups/2/data_sources",
    type: "json",
    data: {
      data_source_id: 1,
    },
  },
  {
    route: "/api/destinations",
    type: "json",
    data: {
      name: "Test Email Destination",
      options: {
        addresses: "test@example.com",
      },
      type: "email",
    },
  },
];
