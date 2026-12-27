using System.Windows;

namespace LabStudio;

public partial class ResetConfirmationWindow : Window
{
    public ResetConfirmationWindow(string selection)
    {
        InitializeComponent();
        SelectionText.Text = selection;
    }

    private void Confirm_Click(object sender, RoutedEventArgs e) => DialogResult = true;
}
