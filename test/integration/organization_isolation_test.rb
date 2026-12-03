require "test_helper"

class OrganizationIsolationTest < ActionDispatch::IntegrationTest
  include StaffAuthenticationTestHelper

  setup do
    @organization = Organization.create!(name: "Sunrise Solar")
    @other_organization = Organization.create!(name: "Hill Solar")
    @job = @organization.installation_jobs.create!(customer_name: "Asha Rao", site_address: "12 Sunrise Lane")
    @other_job = @other_organization.installation_jobs.create!(customer_name: "Dev Shah", site_address: "8 Hill Road")
    sign_in_as_staff(@organization)
  end

  test "each organization's staff sees only its own jobs and organization name" do
    get root_path
    assert_response :success
    assert_select "header p", @organization.name
    assert_select ".job-list a[href=?]", job_path(@job), text: @job.customer_name
    assert_select ".job-list a[href=?]", job_path(@other_job), count: 0

    delete session_path
    sign_in_as_staff(@other_organization)
    get jobs_path
    assert_response :success
    assert_select "header p", @other_organization.name
    assert_select ".job-list a[href=?]", job_path(@other_job), text: @other_job.customer_name
    assert_select ".job-list a[href=?]", job_path(@job), count: 0
  end

  test "another organization's job detail returns not found" do
    get job_path(@other_job)
    assert_response :not_found
  end

  test "cross-organization checklist writes leave the database unchanged" do
    item = @other_job.checklist_items.create!(title: "Survey roof")

    assert_no_difference("ChecklistItem.count") do
      post job_checklist_items_path(@other_job), params: { checklist_item: { title: "Check roof access" } }
      assert_response :not_found
    end

    assert_no_changes -> { item.reload.attributes } do
      patch job_checklist_item_path(@other_job, item), params: { state: "complete" }
      assert_response :not_found
    end
  end

  test "new jobs belong to the signed-in organization even when another organization is submitted" do
    assert_difference -> { @organization.installation_jobs.count }, 1 do
      assert_no_difference -> { @other_organization.installation_jobs.count } do
        post jobs_path, params: {
          job: { customer_name: "Mira Sen", site_address: "3 Lake Road", organization_id: @other_organization.id }
        }
      end
    end

    job = @organization.installation_jobs.find_by!(customer_name: "Mira Sen")
    assert_response :see_other
    assert_redirected_to job_path(job)
  end
end
