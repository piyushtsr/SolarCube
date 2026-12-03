require "test_helper"

class JobPermissionsTest < ActionDispatch::IntegrationTest
  setup do
    @password = SecureRandom.hex(24)
    @organization = Organization.create!(name: "Sunrise Solar")
    other_organization = Organization.create!(name: "Hill Solar")
    @coordinator = create_staff(@organization, "coordinator", :coordinator)
    @technician = create_staff(@organization, "technician", :technician)
    @second_technician = create_staff(@organization, "second-tech", :technician)
    @foreign_technician = create_staff(other_organization, "foreign-tech", :technician)
    @job = @organization.installation_jobs.create!(customer_name: "Asha Rao", site_address: "12 Sunrise Lane")
    @assigned_job = @organization.installation_jobs.create!(customer_name: "Dev Shah", site_address: "8 Hill Road", technician: @technician)
    @foreign_job = other_organization.installation_jobs.create!(customer_name: "Mira Sen", site_address: "3 Lake Road")
    @item = @assigned_job.checklist_items.create!(title: "Survey roof")
  end

  test "a coordinator can assign and unassign using the organization's technician list" do
    sign_in(@coordinator)
    get job_path(@job)
    assert_response :success
    assert_select "select[name='job_assignment[technician_id]'] option" do |options|
      assert_equal ["", @second_technician.id.to_s, @technician.id.to_s], options.map { |option| option["value"] }
    end

    assign(@job, @technician.id)
    assert_response :see_other
    assert_redirected_to job_path(@job)
    assert_equal @technician, @job.reload.technician
    follow_redirect!
    assert_select "option[selected][value=?]", @technician.id.to_s

    assign(@job, "")
    assert_response :see_other
    assert_nil @job.reload.technician_id
  end

  test "invalid assignees and foreign jobs cannot be assigned" do
    sign_in(@coordinator)
    [@coordinator.id, @foreign_technician.id, "#{@technician.id}x"].each do |assignee|
      assert_no_changes -> { @assigned_job.reload.attributes } do
        assign(@assigned_job, assignee)
        assert_response :unprocessable_content
        assert_select "[role='alert'] li", "Technician must be a technician in this organization"
      end
    end

    assert_no_changes -> { @foreign_job.reload.attributes } do
      assign(@foreign_job, @technician.id)
      assert_response :not_found
    end
  end

  test "job creation ignores technician assignment parameters" do
    sign_in(@coordinator)
    post jobs_path, params: { job: { customer_name: "New Customer", site_address: "New Lane", technician_id: @technician.id } }

    assert_response :see_other
    assert_nil @organization.installation_jobs.find_by!(customer_name: "New Customer").technician_id
  end

  test "technicians see only assigned jobs and can complete and reopen existing items" do
    sign_in(@technician)
    get jobs_path
    assert_response :success
    assert_select ".job-list a", count: 1, text: @assigned_job.customer_name
    assert_select "a[href=?]", new_job_path, count: 0

    [@job, @foreign_job].each do |job|
      get job_path(job)
      assert_response :not_found
    end

    get job_path(@assigned_job)
    assert_response :success
    assert_select "form[action=?]", assignment_job_path(@assigned_job), count: 0
    assert_select "form[action=?]", job_checklist_items_path(@assigned_job), count: 0
    assert_select "button", "Mark complete"

    patch job_checklist_item_path(@assigned_job, @item), params: { state: "complete" }
    assert_response :see_other
    assert @item.reload.completed_at?

    patch job_checklist_item_path(@assigned_job, @item), params: { state: "pending" }
    assert_response :see_other
    assert_nil @item.reload.completed_at
  end

  test "the status filter cannot surface another technician's approved jobs" do
    @assigned_job.update!(status: :approved)
    @job.update!(status: :approved, technician: @second_technician)
    @foreign_job.update!(status: :approved)
    sign_in(@technician)

    get jobs_path, params: { status: "approved" }, headers: { "Turbo-Frame" => "jobs_results" }

    assert_response :success
    assert_select "turbo-frame#jobs_results .job-list a", count: 1 do |links|
      assert_equal job_path(@assigned_job), links.first["href"]
    end
  end

  test "technicians cannot create jobs or add items or assign a job they can view" do
    sign_in(@technician)
    get new_job_path
    assert_response :forbidden

    assert_no_difference("InstallationJob.count") do
      post jobs_path, params: { job: { customer_name: "New Customer", site_address: "New Lane" } }
      assert_response :forbidden
    end

    assert_no_difference("ChecklistItem.count") do
      post job_checklist_items_path(@assigned_job), params: { checklist_item: { title: "New task" } }
      assert_response :forbidden
      post job_checklist_items_path(@job), params: { checklist_item: { title: "New task" } }
      assert_response :not_found
    end

    assert_no_changes -> { @assigned_job.reload.attributes } do
      assign(@assigned_job, @second_technician.id)
      assert_response :forbidden
    end
  end

  test "reassignment removes access from a technician with an existing session" do
    sign_in(@technician)
    get job_path(@assigned_job)
    assert_response :success

    open_session do |coordinator_session|
      coordinator_session.post session_path, params: { email_address: @coordinator.email_address, password: @password }
      assert_equal 303, coordinator_session.response.status
      coordinator_session.patch assignment_job_path(@assigned_job), params: { job_assignment: { technician_id: @second_technician.id } }
      assert_equal 303, coordinator_session.response.status
    end

    get job_path(@assigned_job)
    assert_response :not_found
    assert_no_changes -> { @item.reload.attributes } do
      patch job_checklist_item_path(@assigned_job, @item), params: { state: "complete" }
      assert_response :not_found
    end

    sign_in(@second_technician)
    get job_path(@assigned_job)
    assert_response :success
  end

  test "a signed-in staff account without a role cannot access jobs or write checklist items" do
    sign_in(create_staff(@organization, "unconfigured", nil))

    [root_path, job_path(@job), new_job_path].each do |path|
      get path
      assert_response :forbidden
      assert_select "h1", "Staff role required"
    end

    assert_no_changes -> { @item.reload.attributes } do
      patch job_checklist_item_path(@assigned_job, @item), params: { state: "complete" }
      assert_response :forbidden
    end
  end

  private

  def create_staff(organization, name, role)
    organization.users.create!(email_address: "#{name}@example.test", password: @password, role: role)
  end

  def sign_in(user)
    post session_path, params: { email_address: user.email_address, password: @password }
    assert_response :see_other
  end

  def assign(job, technician_id)
    patch assignment_job_path(job), params: { job_assignment: { technician_id: technician_id } }
  end
end
