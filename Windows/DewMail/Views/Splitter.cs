using Microsoft.UI.Input;
using Microsoft.UI.Xaml.Controls;

namespace DewMail.Views;

/// The handle on the line between the list and the conversation: a little wider than the line, with the
/// resize cursor (which only a control's subclass can set in WinUI).
public sealed class Splitter : Grid
{
    public Splitter()
    {
        Background = Theme.Transparent;   // hit-testable everywhere, not just on the line
        ProtectedCursor = InputSystemCursor.Create(InputSystemCursorShape.SizeWestEast);
    }
}
