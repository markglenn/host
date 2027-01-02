defmodule Homeyard.Home.AppsTest do
  use Homeyard.DataCase

  alias Homeyard.Containers.Container
  alias Homeyard.Home
  alias Homeyard.Home.Apps

  defp container(name, labels \\ %{}) do
    Container.new(%{
      "Id" => "id-#{System.unique_integer([:positive])}",
      "Names" => ["/#{name}"],
      "State" => "running",
      "Ports" => [],
      "Image" => name,
      "Labels" => labels
    })
  end

  defp service(project, service, labels \\ %{}) do
    labels =
      Map.merge(
        %{"com.docker.compose.project" => project, "com.docker.compose.service" => service},
        labels
      )

    container("#{project}-#{service}-1", labels)
  end

  defp names(containers), do: Enum.map(containers, & &1.name)

  test "knows an app again after an update" do
    assert Apps.key(service("a", "web")) == Apps.key(service("a", "web"))
    assert Apps.key(service("a", "web")) == "a/web"
    assert Apps.key(container("web")) == "web"

    second = service("a", "web", %{"com.docker.compose.container-number" => "2"})
    assert Apps.key(second) == "a/web/2"
  end

  test "keeps the order, with new apps at the end" do
    all = for name <- ~w(d B a c), do: container(name)
    helper = container("db", %{"homeyard.helper" => "true"})
    arrange = fn containers -> containers |> Apps.arrange(Apps.get()) |> elem(0) |> names() end

    assert arrange.([helper | all]) == ~w(a B c d)
    Apps.move("d", 0, ~w(a B c d))
    assert arrange.(all) == ~w(d a B c)
    assert arrange.([container("A new one") | all]) == ["d", "a", "B", "c", "A new one"]

    Apps.shift("d", :right, ~w(d a B c))
    assert arrange.(all) == ~w(a d B c)
    Apps.shift("a", :left, ~w(a d B c))
    Apps.shift("c", :right, ~w(a d B c))
    assert arrange.(all) == ~w(a d B c)
    Apps.move("a", 99, ~w(a d B c))
    assert arrange.(all) == ~w(d B c a)

    # An app that is gone for a while, such as for an update, keeps its place
    without = Enum.reject(all, &(&1.name == "B"))
    assert arrange.(without) == ~w(d c a)
    Apps.move("a", 0, ~w(d c a))
    assert arrange.(all) == ~w(a d B c)

    assert Apps.move("unknown", 0, ~w(a d B c)) == Apps.get()
  end

  test "hides apps, which keep their place" do
    all = for name <- ~w(a b c), do: container(name)
    Apps.move("b", 0, ~w(a b c))
    Apps.hide("b")
    apps = Apps.hide("b")
    assert {[%{name: "a"}, %{name: "c"}], [%{name: "b"}]} = Apps.arrange(all, apps)

    apps = Apps.move("c", 0, ~w(a c))
    assert {shown, _} = Apps.arrange(all, apps)
    assert names(shown) == ~w(c a)

    assert {shown, []} = Apps.arrange(all, Apps.show("b"))
    assert names(shown) == ~w(b c a)

    assert Apps.reset() == %Apps{}
    assert Apps.get() == %Apps{}
  end

  test "tells other pages, and ignores what it can't read" do
    Home.subscribe()
    Task.await(Task.async(fn -> Apps.hide("a") end))
    assert_receive {:home_apps_changed, %Apps{hidden: ["a"]}}

    Homeyard.Settings.put("home_apps", "[]")
    assert Apps.get() == %Apps{}
  end
end
