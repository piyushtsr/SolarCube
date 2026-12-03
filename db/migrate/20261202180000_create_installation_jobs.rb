class CreateInstallationJobs < ActiveRecord::Migration[8.1]
  def change
    create_table :installation_jobs do |t|
      t.string :customer_name, null: false
      t.text :site_address, null: false

      t.timestamps
    end
  end
end
