require "test_helper"

class ChecklistItemsTest < ActionDispatch::IntegrationTest
  include StaffAuthenticationTestHelper

  TURBO_STREAM_HEADERS = { "Accept" => "text/vnd.turbo-stream.html" }.freeze

  setup do
    @organization = sign_in_as_staff
    @job = @organization.installation_jobs.create!(customer_name: "Asha Rao", site_address: "12 Sunrise Lane")
  end

  test "creates and lists an item only on the job from the route" do
    other_job = @organization.installation_jobs.create!(customer_name: "Dev Shah", site_address: "8 Hill Road")
    @job.checklist_items.create!(title: "Survey roof")

    assert_difference("ChecklistItem.count", 1) do
      post job_checklist_items_path(@job), params: {
        checklist_item: { title: "Check roof access", installation_job_id: other_job.id }
      }
    end

    assert @job.checklist_items.exists?(title: "Check roof access")
    assert_response :see_other
    assert_redirected_to job_path(@job)

    follow_redirect!
    assert_response :success
    assert_select 'section[aria-labelledby="checklist-heading"] li span:first-child' do |items|
      assert_equal ["Survey roof", "Check roof access"], items.map(&:text)
    end
    assert_select 'label[for="checklist_item_title"]', "Checklist item title"
    assert_select 'input[id="checklist_item_title"][name="checklist_item[title]"]'

    get job_path(other_job)
    assert_response :success
    assert_select 'section[aria-labelledby="checklist-heading"] li', count: 0
  end

  test "renders the job and its existing checklist when the title is blank" do
    @job.checklist_items.create!(title: "Survey roof")

    assert_no_difference("ChecklistItem.count") do
      post job_checklist_items_path(@job), params: { checklist_item: { title: "" } }
    end

    assert_response :unprocessable_content
    assert_select "dd", @job.customer_name
    assert_select '[role="alert"] li', "Title can't be blank"
    assert_select 'section[aria-labelledby="checklist-heading"] ul.checklist li span', "Survey roof"
  end

  test "completes and reopens an item from its job detail page" do
    item = @job.checklist_items.create!(title: "Survey roof")
    item_path = job_checklist_item_path(@job, item)

    get job_path(@job)
    assert_response :success
    assert_select "li span", "Pending"
    assert_select "form[action=?]", item_path do
      assert_select 'input[name="_method"][value="patch"]'
      assert_select 'input[name="state"][value="complete"]'
      assert_select "button", "Mark complete"
    end

    freeze_time do
      patch item_path, params: { state: "complete" }
      assert_equal Time.current, item.reload.completed_at
    end
    assert_response :see_other
    assert_redirected_to job_path(@job)
    follow_redirect!
    assert_select "li span", "Complete"
    assert_select "form[action=?]", item_path do
      assert_select 'input[name="state"][value="pending"]'
      assert_select "button", "Reopen"
    end

    patch item_path, params: { state: "pending" }
    assert_response :see_other
    assert_redirected_to job_path(@job)
    assert_nil item.reload.completed_at
    follow_redirect!
    assert_select "li span", "Pending"
  end

  test "repeating completion preserves the original timestamp" do
    original_completion = 1.day.ago.change(usec: 0)
    item = @job.checklist_items.create!(title: "Survey roof", completed_at: original_completion)

    patch job_checklist_item_path(@job, item), params: { state: "complete" }

    assert_response :see_other
    assert_equal original_completion, item.reload.completed_at
  end

  test "a checklist update streams the row, progress, and technician review eligibility" do
    password = SecureRandom.hex(24)
    technician = @organization.users.create!(email_address: "technician@example.test", password: password, role: :technician)
    @job.update!(technician: technician)
    post session_path, params: { email_address: technician.email_address, password: password }
    item = @job.checklist_items.create!(title: "Survey roof")

    patch job_checklist_item_path(@job, item), params: { state: "complete" }, headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_equal "text/vnd.turbo-stream.html", response.media_type
    assert item.reload.completed_at?
    assert_select "turbo-stream[action='replace'][target=?] template button[id=?][autofocus]",
      "checklist_item_#{item.id}", "action_checklist_item_#{item.id}", text: "Reopen"
    assert_select "turbo-stream[target=?] template progress[value='1'][max='1']", "checklist_progress_installation_job_#{@job.id}"
    assert_select "turbo-stream[target=?] template button", "review_installation_job_#{@job.id}", text: "Submit for review"

    patch job_checklist_item_path(@job, item), params: { state: "pending" }, headers: TURBO_STREAM_HEADERS

    assert_response :success
    assert_nil item.reload.completed_at
    assert_select "turbo-stream[target=?] template progress[value='0']", "checklist_progress_installation_job_#{@job.id}"
    assert_select "turbo-stream[target=?] template p", "review_installation_job_#{@job.id}", text: /Complete all checklist items/
  end

  test "a stale Turbo update displays the error and replaces controls with the locked state" do
    item = @job.checklist_items.create!(title: "Survey roof", completed_at: Time.current)
    @job.update!(status: :awaiting_review)

    assert_no_changes -> { item.reload.attributes } do
      patch job_checklist_item_path(@job, item), params: { state: "pending" }, headers: TURBO_STREAM_HEADERS
    end

    assert_response :unprocessable_content
    assert_equal "text/vnd.turbo-stream.html", response.media_type
    assert_select "turbo-stream[target=?] template p[role='alert'][autofocus]", "checklist_installation_job_#{@job.id}",
      text: /only be changed while the job is in progress/
    assert_select "turbo-stream[target=?] template button", "checklist_installation_job_#{@job.id}", count: 0
    assert_select "turbo-stream[target=?] template dd", "status_installation_job_#{@job.id}", text: "Awaiting review"
    assert_select "turbo-stream[target=?] template button", "review_installation_job_#{@job.id}", text: "Approve"
  end

  test "rejects unsupported and missing states without changing the record" do
    item = @job.checklist_items.create!(title: "Survey roof", completed_at: 1.day.ago)
    original_attributes = item.reload.attributes

    [{ state: "toggle" }, {}].each do |parameters|
      patch job_checklist_item_path(@job, item), params: parameters
      assert_response :unprocessable_content
      assert_equal original_attributes, item.reload.attributes
    end
  end

  test "returns not found for an item belonging to another job" do
    item = @job.checklist_items.create!(title: "Survey roof")
    other_job = @organization.installation_jobs.create!(customer_name: "Dev Shah", site_address: "8 Hill Road")

    patch job_checklist_item_path(other_job, item), params: { state: "complete" }

    assert_response :not_found
    assert_nil item.reload.completed_at

    patch job_checklist_item_path(other_job, item), params: { state: "complete" }, headers: TURBO_STREAM_HEADERS

    assert_response :not_found
    assert_select 'turbo-stream[target="job_detail"] template [role="alert"]', "Checklist item unavailable"
    assert_nil item.reload.completed_at
  end
end
