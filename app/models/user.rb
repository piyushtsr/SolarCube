class User < ApplicationRecord
  has_secure_password
  belongs_to :organization, inverse_of: :users
  has_many :sessions, dependent: :destroy

  enum :role, { coordinator: "coordinator", technician: "technician" }, validate: { allow_nil: true }

  normalizes :email_address, with: ->(e) { e.strip.downcase }
end
