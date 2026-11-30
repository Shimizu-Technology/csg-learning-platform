module Api
  module V1
    # Returns the signed-in account's own active memberships in activated
    # schools. Account-level so multi-school members can list their choices
    # before selecting a school or when switching schools.
    class MySchoolsController < ApplicationController
      self.school_access = :account

      before_action :authenticate_user!
      include AuthenticatedRateLimits

      def index
        render json: { schools: SchoolContext.selectable_schools_for(current_user, pending: true) }
      end
    end
  end
end
