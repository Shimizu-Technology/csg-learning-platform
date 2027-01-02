require "test_helper"

class CodeWorkspaceRefusalHandlingTest < ActionController::TestCase
  class ProbeController < ActionController::API
    include CodeWorkspaceRefusalHandling

    def minimal
      raise CodeWorkspace::Refused.new(
        CodeWorkspace::Refusal.new(
          code: "workspace_not_released",
          message: "The new workspace for python isn't available to switch on yet."
        )
      )
    end

    def course_rule
      raise CodeWorkspace::Refused.new(
        CodeWorkspace::Refusal.new(
          code: "workspace_course_rule",
          message: "1 exercises on Intro to Python need the new python workspace: Receipt. Fall 2027 and 2 other cohorts haven't switched python on.",
          exercises: [ { id: 101, title: "Receipt", lesson_title: "Variables" } ],
          cohorts: [ { id: 202, name: "Fall 2027" } ],
          hidden_cohort_count: 2
        )
      )
    end
  end

  tests ProbeController

  setup do
    @routes = ActionDispatch::Routing::RouteSet.new
    @routes.draw do
      get "minimal" => "code_workspace_refusal_handling_test/probe#minimal"
      get "course_rule" => "code_workspace_refusal_handling_test/probe#course_rule"
    end
  end

  test "ApplicationController includes CodeWorkspaceRefusalHandling" do
    assert_includes ApplicationController.ancestors, CodeWorkspaceRefusalHandling
  end

  test "renders HTTP 422 with exact pinned refusal body for minimal refusal" do
    get :minimal

    assert_response :unprocessable_entity
    body = response.parsed_body
    assert_equal %w[error message exercises cohorts hidden_cohort_count], body.keys
    assert_equal(
      {
        "error" => "workspace_not_released",
        "message" => "The new workspace for python isn't available to switch on yet.",
        "exercises" => [],
        "cohorts" => [],
        "hidden_cohort_count" => 0
      },
      body
    )
  end

  test "renders HTTP 422 with exercises, visible cohorts, and hidden_cohort_count" do
    get :course_rule

    assert_response :unprocessable_entity
    body = response.parsed_body
    assert_equal %w[error message exercises cohorts hidden_cohort_count], body.keys
    assert_equal "workspace_course_rule", body["error"]
    assert_equal [ { "id" => 101, "title" => "Receipt", "lesson_title" => "Variables" } ], body["exercises"]
    assert_equal [ { "id" => 202, "name" => "Fall 2027" } ], body["cohorts"]
    assert_equal 2, body["hidden_cohort_count"]
  end
end
