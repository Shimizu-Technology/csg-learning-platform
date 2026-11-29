# Hafa Class W3-A: per-school brand on the school record.
#
# Adds nullable brand columns to `schools` (a small table nothing hot joins).
# No rows are written. CSG keeps its brand on the deployment settings
# (SchoolBrand), so its row leaves these columns null and its output does not
# change. Display name and time zone already live in `name` and `time_zone`.
#
# One Rails-managed DDL transaction; SET LOCAL bounds both lock waits and the
# statements themselves.
class AddBrandToSchools < ActiveRecord::Migration[8.1]
  def up
    bound_statements

    add_column :schools, :short_name, :string
    add_column :schools, :logo_url, :string
    add_column :schools, :accent_color, :string
    add_column :schools, :support_email, :string
    add_column :schools, :email_sender_name, :string

    add_check_constraint :schools, "short_name IS NULL OR (btrim(short_name) <> '' AND char_length(short_name) <= 60)",
      name: "schools_short_name_length"
    add_check_constraint :schools, "logo_url IS NULL OR (char_length(logo_url) <= 500 AND (logo_url ~ '^https://[^[:space:]]+$' OR logo_url ~ '^/[A-Za-z0-9._-][A-Za-z0-9._/-]*$'))",
      name: "schools_logo_url_format"
    add_check_constraint :schools, "accent_color IS NULL OR accent_color ~ '^#[0-9a-f]{6}$'", name: "schools_accent_color_format"
    add_check_constraint :schools, "support_email IS NULL OR (char_length(support_email) <= 254 AND support_email ~ '^[^@[:space:]]+@[^@[:space:]]+$')",
      name: "schools_support_email_format"
    add_check_constraint :schools, "email_sender_name IS NULL OR (btrim(email_sender_name) <> '' AND char_length(email_sender_name) <= 80 AND email_sender_name !~ '[<>\"@\\r\\n]')",
      name: "schools_email_sender_name_safe"
  end

  def down
    bound_statements

    %w[schools_short_name_length schools_logo_url_format schools_accent_color_format schools_support_email_format schools_email_sender_name_safe].each do |name|
      remove_check_constraint :schools, name: name
    end
    remove_column :schools, :email_sender_name
    remove_column :schools, :support_email
    remove_column :schools, :accent_color
    remove_column :schools, :logo_url
    remove_column :schools, :short_name
  end

  private

  def bound_statements
    execute "SET LOCAL lock_timeout = '5s'"
    execute "SET LOCAL statement_timeout = '30s'"
  end
end
