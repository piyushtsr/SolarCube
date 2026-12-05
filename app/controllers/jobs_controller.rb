class JobsController < ApplicationController
  include OperationTelemetry

  prepend_around_action only: :handover do |_controller, action|
    log_operation("handover_pdf", &action)
  end

  prepend_before_action :no_store, only: :handover
  before_action :require_organization, :require_job_role
  before_action :load_job, only: %i[show assignment handover]
  before_action :require_coordinator, only: %i[new create assignment handover]

  def index
    @status = params[:status] if InstallationJob.statuses.key?(params[:status])
    jobs = @status ? accessible_jobs.where(status: @status) : accessible_jobs
    @jobs = jobs.order(created_at: :desc, id: :desc).load
  end

  def new
    @job = current_organization.installation_jobs.build
  end

  def create
    @job = current_organization.installation_jobs.build(job_params)

    if @job.save
      redirect_to job_path(@job), status: :see_other
    else
      render :new, status: :unprocessable_content
    end
  end

  def show
    @checklist_item = @job.checklist_items.build
  end

  def handover
    return head :not_found unless @job.approved?

    report = InstallationHandoverPdf.new(@job)
    pdf = report.render
    @operation_photo_errors = report.skipped_photo_errors
    send_data pdf,
      filename: "installation-handover-#{@job.id}.pdf",
      type: "application/pdf", disposition: :attachment
  end

  def assignment
    submitted_id = params.expect(job_assignment: [:technician_id]).fetch(:technician_id)
    technician_id = Integer(submitted_id.to_s, 10, exception: false)
    technician = current_organization.users.technician.find_by(id: technician_id) if technician_id

    if (submitted_id == "" || technician) && @job.update(technician: technician)
      redirect_to job_path(@job), status: :see_other
    else
      @job.errors.add(:technician, "must be a technician in this organization") if @job.errors.empty?
      @assignment_errors = @job.errors.full_messages
      @checklist_item = @job.checklist_items.build
      render :show, status: :unprocessable_content
    end
  end

  def submit_for_review
    review_job(authorized: Current.user.technician?, &:submit_for_review)
  end

  def approve
    review_job(authorized: current_coordinator?, &:approve)
  end

  def send_back
    review_job(authorized: current_coordinator?) do |job|
      job.send_back(params.permit(:review_note)[:review_note])
    end
  end

  private

  def review_job(authorized:)
    result = InstallationJob.transaction do
      @job = accessible_jobs.lock.find(params[:id])
      next :forbidden unless authorized

      yield(@job) ? :saved : :invalid
    end
    return head :forbidden if result == :forbidden
    return redirect_to job_path(@job), status: :see_other if result == :saved

    @review_errors = @job.errors.full_messages
    @checklist_item = @job.checklist_items.build
    render :show, status: :unprocessable_content
  end

  def load_job
    @job = accessible_jobs.find(params[:id])
  end

  def job_params
    params.expect(job: %i[customer_name site_address])
  end
end
