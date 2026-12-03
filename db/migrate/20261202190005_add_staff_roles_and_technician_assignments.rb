class AddStaffRolesAndTechnicianAssignments < ActiveRecord::Migration[8.1]
  def change
    add_column :users, :role, :string
    add_reference :installation_jobs, :technician, foreign_key: { to_table: :users }
  end
end
