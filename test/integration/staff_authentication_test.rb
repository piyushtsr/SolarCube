require "test_helper"

class StaffAuthenticationTest < ActionDispatch::IntegrationTest
  setup do
    @password = SecureRandom.hex(24)
    organization = Organization.create!(name: "Solar Operations")
    @staff = organization.users.create!(email_address: "staff@example.test", password: @password, role: :coordinator)
    @job = organization.installation_jobs.create!(customer_name: "Asha Rao", site_address: "12 Sunrise Lane")
  end

  test "signed-out staff are redirected from protected job pages" do
    [root_path, jobs_path, new_job_path, job_path(@job)].each do |path|
      get path
      assert_redirected_to new_session_path
    end

    follow_redirect!
    assert_response :success
    assert_select "h1", "Staff sign in"
  end

  test "signed-out staff cannot create jobs or write checklist items" do
    item = @job.checklist_items.create!(title: "Survey roof")

    assert_no_difference("InstallationJob.count") do
      post jobs_path, params: { job: { customer_name: "Dev Shah", site_address: "8 Hill Road" } }
      assert_redirected_to new_session_path
    end

    assert_no_difference("ChecklistItem.count") do
      post job_checklist_items_path(@job), params: { checklist_item: { title: "Check access" } }
      assert_redirected_to new_session_path
    end

    assert_no_changes -> { item.reload.attributes } do
      patch job_checklist_item_path(@job, item), params: { state: "complete" }
      assert_redirected_to new_session_path
    end

    post session_path, params: { email_address: @staff.email_address, password: @password }
    assert_redirected_to root_path
  end

  test "valid credentials create a session and return staff to the requested job" do
    get job_path(@job)
    assert_redirected_to new_session_path

    assert_difference -> { @staff.sessions.count }, 1 do
      post session_path, params: { email_address: @staff.email_address, password: @password }
    end

    assert_response :see_other
    assert_redirected_to job_path(@job)
    follow_redirect!
    assert_response :success
    assert_select "button", "Sign out"
  end

  test "invalid credentials show an error without creating a session" do
    assert_no_difference("Session.count") do
      post session_path, params: { email_address: @staff.email_address, password: SecureRandom.hex(24) }
    end

    assert_redirected_to new_session_path
    follow_redirect!
    assert_select '[role="alert"]', "Try another email address or password."
    get job_path(@job)
    assert_redirected_to new_session_path
  end

  test "signing out destroys the session and blocks subsequent access" do
    post session_path, params: { email_address: @staff.email_address, password: @password }
    assert_response :see_other

    assert_difference -> { @staff.sessions.count }, -1 do
      delete session_path
    end

    assert_response :see_other
    assert_redirected_to new_session_path
    get job_path(@job)
    assert_redirected_to new_session_path
  end
end
