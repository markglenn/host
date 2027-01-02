defmodule Homeyard.ContainersFixtures do
  @moduledoc """
  This module defines containers like Docker returns them.
  """

  @doc """
  A container in a list.
  """
  def listed_container(attrs \\ %{}) do
    Map.merge(
      %{
        "Id" => "abc",
        "Names" => ["/web"],
        "State" => "running",
        "Status" => "Up 2 hours",
        "Ports" => [
          %{"IP" => "0.0.0.0", "PrivatePort" => 80, "PublicPort" => 8080, "Type" => "tcp"}
        ],
        "Image" => "nginx:latest",
        "Labels" => %{}
      },
      attrs
    )
  end

  @doc """
  A container by itself, which Docker describes in another way.
  """
  def inspected_container(attrs \\ %{}) do
    Map.merge(
      %{
        "Id" => "abc",
        "Name" => "/web",
        "State" => %{"Status" => "exited", "ExitCode" => 2},
        "Config" => %{"Image" => "nginx:latest", "Labels" => %{}},
        "HostConfig" => %{"PortBindings" => %{}}
      },
      attrs
    )
  end
end
