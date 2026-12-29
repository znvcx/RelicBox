# Modèles de liaison WPF (INotifyPropertyChanged) pour l'interface RelicBox.

if (-not ('RelicBox.Row' -as [type])) {
    Add-Type -ReferencedAssemblies PresentationCore, WindowsBase, System.ObjectModel, System.Runtime -TypeDefinition @'
using System.ComponentModel;
using System.Windows;
namespace RelicBox {
    public class Row : INotifyPropertyChanged {
        bool selected;
        public string Id { get; set; }
        public string Category { get; set; }
        public string Name { get; set; }
        public string Detail { get; set; }
        public string SizeText { get; set; }
        public string Badge { get; set; }
        public long Size { get; set; }
        public bool Default { get; set; }
        public bool IsNew { get; set; }
        public string Group { get; set; }
        public bool Suggested { get; set; }
        public Visibility BadgeVisibility { get { return string.IsNullOrEmpty(Badge) ? Visibility.Collapsed : Visibility.Visible; } }
        public bool IsSelected { get { return selected; } set { selected = value; if (PropertyChanged != null) PropertyChanged(this, new PropertyChangedEventArgs("IsSelected")); } }
        public event PropertyChangedEventHandler PropertyChanged;
    }
    public class Choice { public string Label { get; set; } public string Value { get; set; } }
    public class Setting { public string Label { get; set; } public string Value { get; set; } public string Step { get; set; } public string Action { get; set; } public string ActionName { get; set; } }
    public class Group : INotifyPropertyChanged {
        bool? state;
        public string Id { get; set; } public string Title { get; set; } public string Text { get; set; } public string Examples { get; set; } public string Count { get; set; }
        public string Action { get; set; } public string ActionName { get; set; } public bool CanToggle { get; set; }
        public Visibility ToggleVisibility { get { return CanToggle ? Visibility.Visible : Visibility.Collapsed; } }
        // Souris, clavier et lecteur d'écran passent tous par ici. Coché en partie : un clic garde tout le groupe.
        public bool? State { get { return state; } set { bool keep = state != true; state = keep; if (Toggled != null) Toggled(this, keep); } }
        public System.Action<Group, bool> Toggled { get; set; }
        public void Refresh(string count, bool? value) { Count = count; state = value; if (PropertyChanged != null) PropertyChanged(this, new PropertyChangedEventArgs(null)); }
        public event PropertyChangedEventHandler PropertyChanged;
    }
    public class Place : INotifyPropertyChanged {
        bool selected;
        public string Label { get; set; } public string Text { get; set; } public string Path { get; set; }
        public System.Action<Place> Chosen { get; set; }
        public bool IsSelected { get { return selected; } set { bool changed = selected != value; selected = value; if (changed && PropertyChanged != null) PropertyChanged(this, new PropertyChangedEventArgs("IsSelected")); if (changed && value && Chosen != null) Chosen(this); } }
        public event PropertyChangedEventHandler PropertyChanged;
    }
    public class Step { public string Id { get; set; } public string Label { get; set; } public string Mark { get; set; } public string FullName { get; set; } public bool Current { get; set; } public bool Enabled { get; set; } public bool Dimmed { get; set; } }
}
'@
}
