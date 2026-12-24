defmodule PinchflatWeb.Helpers.LiveRefresh do
  @moduledoc """
  Keeps a LiveView up to date while Pinchfork works in the background. The view gets a `:refresh`
  message soon after jobs start or finish, however many do, and every so often in between because
  a running check finds videos without any job starting or stopping.
  """

  import Phoenix.LiveView

  @after_change :timer.seconds(1)
  @in_between :timer.seconds(15)

  def attach(socket) do
    if connected?(socket) do
      PinchflatWeb.Endpoint.subscribe("job:state")
      Process.send_after(self(), :refresh_in_between, @in_between)
    end

    socket
    |> put_private(:refresh_due, false)
    |> attach_hook(:live_refresh, :handle_info, &handle/2)
  end

  defp handle(%{topic: "job:state", event: "change"}, %{private: %{refresh_due: true}} = socket), do: {:halt, socket}

  defp handle(%{topic: "job:state", event: "change"}, socket) do
    Process.send_after(self(), :refresh, @after_change)
    {:halt, put_private(socket, :refresh_due, true)}
  end

  defp handle(:refresh_in_between, socket) do
    Process.send_after(self(), :refresh_in_between, @in_between)
    if !socket.private.refresh_due, do: send(self(), :refresh)

    {:halt, socket}
  end

  defp handle(:refresh, socket), do: {:cont, put_private(socket, :refresh_due, false)}
  defp handle(_message, socket), do: {:cont, socket}
end
