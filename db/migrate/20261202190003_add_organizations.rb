class AddOrganizations < ActiveRecord::Migration[8.1]
  def change
    create_table :organizations do |t|
      t.string :name, null: false
      t.timestamps
    end

    add_reference :users, :organization, foreign_key: true
    add_reference :installation_jobs, :organization, foreign_key: true
  end
end
