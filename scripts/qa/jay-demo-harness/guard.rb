url = ENV.fetch("DATABASE_URL")
abort "Jay harness requires the owned loopback database" unless
  ENV["RAILS_ENV"] == "test" &&
    ENV["PRIMARY_DATABASE_URL"] == url &&
    url.match?(%r{\Apostgresql://127\.0\.0\.1:55437/csg_qa_demo_\d{8}\z}) &&
    ENV.keys.none? { |key| key.start_with?("PG") }
