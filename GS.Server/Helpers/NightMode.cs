/*Copyright(C) 2019-2026 Rob Morgan (robert.morgan.e@gmail.com)

    This program is free software: you can redistribute it and/or modify
    it under the terms of the GNU General Public License as published
    by the Free Software Foundation, either version 3 of the License, or
    (at your option) any later version.

    This program is distributed in the hope that it will be useful,
    but WITHOUT ANY WARRANTY; without even the implied warranty of
    MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
    GNU General Public License for more details.

    You should have received a copy of the GNU General Public License
    along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */
using GS.Principles;
using GS.Shared;
using MaterialDesignThemes.Wpf;
using System;
using System.Reflection;
using System.Threading;
using System.Windows;
using System.Windows.Media;
using System.Windows.Media.Effects;
using System.Windows.Threading;

namespace GS.Server.Helpers
{
    /// <summary>
    /// Shows every GS Server window in shades of red.
    /// It filters the finished picture, so images, charts and the 3D model are covered too.
    /// Windows file and error boxes are drawn by Windows and keep their own colors.
    /// </summary>
    internal static class NightMode
    {
        private static NightModeEffect _effect;
        private static bool _hooked;

        /// <summary>
        /// Brings the screen in line with the settings. Call on the UI thread.
        /// </summary>
        public static void Apply()
        {
            try
            {
                if (Settings.Settings.NightMode) { Start(); } else { Stop(); }
                ApplyBaseTheme();
            }
            catch (Exception ex)
            {
                Fail(ex.Message);
            }
        }

        /// <summary>
        /// Night mode always uses the dark theme, the light one would be a bright red screen
        /// </summary>
        public static void ApplyBaseTheme()
        {
            var paletteHelper = new PaletteHelper();
            var theme = paletteHelper.GetTheme();
            theme.SetBaseTheme(Settings.Settings.DarkTheme || Settings.Settings.NightMode ? Theme.Dark : Theme.Light);
            paletteHelper.SetTheme(theme);
        }

        private static void Start()
        {
            if (_effect == null)
            {
                _effect = new NightModeEffect();
                // Without a handler WPF throws when a display driver rejects the shader
                EventManager.RegisterClassHandler(typeof(Window), FrameworkElement.SizeChangedEvent, new SizeChangedEventHandler(OnWindowSized));
                PixelShader.InvalidPixelShaderEncountered += (s, e) => Fail("The display driver rejected the night mode shader");
            }

            if (!_hooked)
            {
                // Menus, tooltips and dialogs open in windows of their own, without a common event.
                // Drawing is a dispatcher operation, so a new window is found before it is first drawn.
                Dispatcher.CurrentDispatcher.Hooks.OperationStarted += OnOperationStarted;
                _hooked = true;
            }
            CoverWindows();
        }

        private static void Stop()
        {
            if (_hooked)
            {
                Dispatcher.CurrentDispatcher.Hooks.OperationStarted -= OnOperationStarted;
                _hooked = false;
            }
            if (_effect == null) return;
            ForEachWindow(content =>
            {
                if (ReferenceEquals(content.Effect, _effect)) content.ClearValue(UIElement.EffectProperty);
            });
        }

        private static void OnOperationStarted(object sender, DispatcherHookEventArgs e)
        {
            try
            {
                CoverWindows();
            }
            catch (Exception ex)
            {
                Fail(ex.Message);
            }
        }

        /// <summary>
        /// Showing a window draws it at once, before the next dispatcher operation. Its first layout comes before that.
        /// </summary>
        private static void OnWindowSized(object sender, SizeChangedEventArgs e)
        {
            var window = (Window)sender;
            if (!_hooked || !window.Dispatcher.CheckAccess() || VisualTreeHelper.GetChildrenCount(window) == 0) return;
            if (VisualTreeHelper.GetChild(window, 0) is UIElement content && !ReferenceEquals(content.Effect, _effect)) content.Effect = _effect;
        }

        private static void CoverWindows()
        {
            ForEachWindow(content =>
            {
                if (!ReferenceEquals(content.Effect, _effect)) content.Effect = _effect;
            });
        }

        private static void ForEachWindow(Action<UIElement> action)
        {
            var dispatcher = Dispatcher.CurrentDispatcher;
            foreach (PresentationSource source in PresentationSource.CurrentSources)
            {
                if (source == null || source.IsDisposed || source.Dispatcher != dispatcher) continue;
                var root = source.RootVisual;
                if (root == null || VisualTreeHelper.GetChildrenCount(root) == 0) continue;
                if (VisualTreeHelper.GetChild(root, 0) is UIElement content) action(content);
            }
        }

        /// <summary>
        /// The screen colors must never stop the mount control, so go back to normal colors
        /// </summary>
        private static void Fail(string message)
        {
            var monitorItem = new MonitorEntry
            {
                Datetime = HiResDateTime.UtcNow, Device = MonitorDevice.Ui, Category = MonitorCategory.Interface,
                Type = MonitorType.Error, Method = MethodBase.GetCurrentMethod()?.Name,
                Thread = Thread.CurrentThread.ManagedThreadId, Message = $"Night mode off|{message}"
            };
            MonitorLog.LogToMonitor(monitorItem);

            Settings.Settings.NightMode = false;
            try { Stop(); }
            catch (Exception) { /* already reported */ }
        }

        private sealed class NightModeEffect : ShaderEffect
        {
            private static readonly DependencyProperty InputProperty =
                RegisterPixelShaderSamplerProperty("Input", typeof(NightModeEffect), 0);

            public NightModeEffect()
            {
                PixelShader = new PixelShader
                {
                    UriSource = new Uri("pack://application:,,,/GS.Server;component/Resources/NightMode.ps")
                };
                UpdateShaderValue(InputProperty);
            }
        }
    }
}
