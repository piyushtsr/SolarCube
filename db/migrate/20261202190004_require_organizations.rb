class RequireOrganizations < ActiveRecord::Migration[8.1]
  def up
    unassigned_users = connection.select_value("SELECT COUNT(*) FROM users WHERE organization_id IS NULL")
    unassigned_jobs = connection.select_value("SELECT COUNT(*) FROM installation_jobs WHERE organization_id IS NULL")

    if unassigned_users.positive? || unassigned_jobs.positive?
      raise ActiveRecord::MigrationError,
        "Assign organizations to #{unassigned_users} users and #{unassigned_jobs} installation jobs before migrating."
    end

    change_column_null :users, :organization_id, false
    change_column_null :installation_jobs, :organization_id, false
  end

  def down
    change_column_null :installation_jobs, :organization_id, true
    change_column_null :users, :organization_id, true
  end
end
