class CreateChecklistItems < ActiveRecord::Migration[8.1]
  def change
    create_table :checklist_items do |t|
      t.string :title, null: false
      t.references :installation_job, null: false, foreign_key: true, index: true

      t.timestamps
    end
  end
end
