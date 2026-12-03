ENV["RAILS_ENV"] ||= "test"
require_relative "../config/environment"
require "rails/test_help"

module StaffAuthenticationTestHelper
  def sign_in_as_staff(organization = Organization.create!(name: "Solar Operations"))
    password = SecureRandom.hex(24)
    user = organization.users.create!(email_address: "staff-#{SecureRandom.hex(8)}@example.test", password: password, role: :coordinator)
    post session_path, params: { email_address: user.email_address, password: password }
    assert_response :see_other
    organization
  end
end

module ActiveSupport
  class TestCase
    # Run tests in parallel with specified workers
    parallelize(workers: :number_of_processors)

    # Setup all fixtures in test/fixtures/*.yml for all tests in alphabetical order.
    fixtures :all

    # Add more helper methods to be used by all tests here...
  end
end
