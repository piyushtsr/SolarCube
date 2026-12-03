require "test_helper"

class InstallationJobsTest < ActionDispatch::IntegrationTest
  include StaffAuthenticationTestHelper

  setup { @organization = sign_in_as_staff }

  test "lists jobs newest first with descending IDs for ties" do
    newest_time = 1.day.ago
    first = @organization.installation_jobs.create!(customer_name: "Asha Rao", site_address: "12 Sunrise Lane", created_at: newest_time)
    second = @organization.installation_jobs.create!(customer_name: "Dev Shah", site_address: "8 Hill Road", created_at: newest_time)
    oldest = @organization.installation_jobs.create!(customer_name: "Mira Sen", site_address: "3 Lake Road", created_at: 2.days.ago)

    get root_path

    assert_response :success
    assert_select "h1", "Installation Jobs"
    assert_select "a[href=?]", new_job_path, "New Installation Job"
    assert_select ".job-list li", count: 3 do |entries|
      [second, first, oldest].zip(entries).each do |job, entry|
        assert_select entry, "a[href=?]", job_path(job), text: job.customer_name
        assert_select entry, ".job-list-address", text: job.site_address
      end
    end

    get job_path(second)
    assert_response :success
    assert_select "a[href=?]", jobs_path, "Back to jobs"
  end

  test "shows an empty state and a creation link when there are no jobs" do
    [root_path, jobs_path].each do |path|
      get path

      assert_response :success
      assert_select "p", "No installation jobs yet."
      assert_select ".job-list", count: 0
      assert_select "a[href=?]", new_job_path, "New Installation Job"
    end
  end

  test "status filtering keeps organization scope and index ordering in a Turbo Frame" do
    newest_time = 1.day.ago
    first = @organization.installation_jobs.create!(customer_name: "First", site_address: "Sunrise Lane", status: :approved, created_at: newest_time)
    second = @organization.installation_jobs.create!(customer_name: "Second", site_address: "Hill Road", status: :approved, created_at: newest_time)
    @organization.installation_jobs.create!(customer_name: "In progress", site_address: "Lake Road")
    foreign = Organization.create!(name: "Hill Solar")
    foreign.installation_jobs.create!(customer_name: "Foreign", site_address: "Hill Road", status: :approved)

    get jobs_path, params: { status: "approved" }, headers: { "Turbo-Frame" => "jobs_results" }

    assert_response :success
    assert_select 'turbo-frame#jobs_results[data-turbo-action="advance"]' do
      assert_select 'form[action="/jobs"][method="get"]'
      assert_select 'select[name="status"] option[selected][value="approved"]', "Approved"
      assert_select '.job-list a[data-turbo-frame="_top"]', count: 2 do |links|
        assert_equal [job_path(second), job_path(first)], links.map { |link| link["href"] }
      end
    end

    get jobs_path, params: { status: "awaiting_review" }
    assert_response :success
    assert_select "h1", "Installation Jobs"
    assert_select "turbo-frame#jobs_results", text: /No installation jobs match this status/

    ["unsupported", { invalid: "approved" }].each do |invalid_status|
      get jobs_path, params: { status: invalid_status }
      assert_response :success
      assert_select ".job-list li", count: 3
    end
  end

  test "creates one installation job and redirects to its details" do
    get new_job_path
    assert_response :success
    assert_select 'form[action="/jobs"][method="post"]' do
      assert_select 'input[name="job[customer_name]"]'
      assert_select 'textarea[name="job[site_address]"]'
    end

    assert_difference("InstallationJob.count", 1) do
      post jobs_path, params: { job: { customer_name: "Asha Rao", site_address: "12 Sunrise Lane" } }
    end

    job = InstallationJob.find_by!(customer_name: "Asha Rao", site_address: "12 Sunrise Lane")
    assert_response :see_other
    assert_redirected_to job_path(job)

    follow_redirect!
    assert_response :success
    assert_select "h1", "Installation Job"
    assert_select "dd", "Asha Rao"
    assert_select "dd", "12 Sunrise Lane"
  end

  test "renders validation errors and keeps entered values without creating a job" do
    assert_no_difference("InstallationJob.count") do
      post jobs_path, params: { job: { customer_name: "Asha Rao", site_address: "" } }
    end

    assert_response :unprocessable_content
    assert_select "h1", "New Installation Job"
    assert_select '[role="alert"] li', "Site address can't be blank"
    assert_select 'input[name="job[customer_name]"][value="Asha Rao"]'
  end
end
