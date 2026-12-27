/* Copyright(C) 2019-2026 Rob Morgan (robert.morgan.e@gmail.com)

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
using System;
using System.Collections.Generic;
using System.Linq;
using System.Reflection;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Input;
using GS.Principles;
using GS.Server.Helpers;
using GS.Shared;
using GS.Shared.Command;

namespace GS.Server.SkyTelescope
{
    /// <summary>
    /// One page for everything that stops a German equatorial mount. Nothing changes until it is saved,
    /// and the saved limits can be tried on the simulator.
    /// </summary>
    public sealed class LimitsPageVm : ObservableObject
    {
        private const double DegreesPerMinute = 0.25;
        private readonly Action<LimitsPageVm> _save;
        private readonly Action _close;
        private CancellationTokenSource _test;

        /// <param name="save">Writes the values to the settings</param>
        /// <param name="close">Closes the page</param>
        public LimitsPageVm(IList<double> flipAngles, IList<double> trackingLimits, IList<double> horizonLimits,
            IEnumerable<ParkPosition> parkPositions, Action<LimitsPageVm> save, Action close)
        {
            FlipAngles = flipAngles;
            TrackingLimits = trackingLimits;
            HorizonLimits = horizonLimits;
            ParkNames = parkPositions.Select(p => p.Name).ToList();
            _save = save;
            _close = close;

            _limitsOn = SkySettings.LimitsOn;
            _flipAngle = SkySettings.HourAngleLimit;
            _trackingLimit = SkySettings.AxisTrackingLimit;
            _meridianAction = ActionOf(SkySettings.LimitTracking, SkySettings.LimitPark);
            _meridianPark = KnownPark(SkySettings.ParkLimitName);
            _horizonLimit = SkySettings.AxisHzTrackingLimit;
            _horizonAction = ActionOf(SkySettings.HzLimitTracking, SkySettings.HzLimitPark);
            _horizonPark = KnownPark(SkySettings.ParkHzLimitName);
            _refuseLowSlews = SkySettings.HzLimitSlewing;

            SaveCommand = new RelayCommand(p => { _save(this); _close(); });
            CancelCommand = new RelayCommand(p => { StopTest(); _close(); });
            TestCommand = new RelayCommand(p => StartOrStopTest());
            Refresh();
        }

        public enum LimitAction { Nothing, Stop, Park }

        public IList<double> FlipAngles { get; }
        public IList<double> TrackingLimits { get; }
        public IList<double> HorizonLimits { get; }
        public IList<string> ParkNames { get; }
        public ICommand SaveCommand { get; }
        public ICommand CancelCommand { get; }
        public ICommand TestCommand { get; }

        private bool _limitsOn;
        public bool LimitsOn { get => _limitsOn; set => Change(ref _limitsOn, value, nameof(LimitsOn)); }

        private double _flipAngle;
        public double FlipAngle { get => _flipAngle; set => Change(ref _flipAngle, value, nameof(FlipAngle)); }

        private double _trackingLimit;
        public double TrackingLimit { get => _trackingLimit; set => Change(ref _trackingLimit, value, nameof(TrackingLimit)); }

        private LimitAction _meridianAction;
        public LimitAction MeridianAction
        {
            get => _meridianAction;
            private set
            {
                Change(ref _meridianAction, value, nameof(MeridianAction));
                OnPropertyChanged(nameof(MeridianActs));
            }
        }
        /// <summary>The second number only counts when the mount stops or parks</summary>
        public bool MeridianActs => MeridianAction != LimitAction.Nothing;
        public bool MeridianWarn { get => MeridianAction == LimitAction.Nothing; set { if (value) { MeridianAction = LimitAction.Nothing; } } }
        public bool MeridianStop { get => MeridianAction == LimitAction.Stop; set { if (value) { MeridianAction = LimitAction.Stop; } } }
        public bool MeridianParks { get => MeridianAction == LimitAction.Park; set { if (value) { MeridianAction = LimitAction.Park; } } }

        private string _meridianPark;
        public string MeridianPark { get => _meridianPark; set => Change(ref _meridianPark, value, nameof(MeridianPark)); }

        private double _horizonLimit;
        public double HorizonLimit { get => _horizonLimit; set => Change(ref _horizonLimit, value, nameof(HorizonLimit)); }

        private LimitAction _horizonAction;
        public LimitAction HorizonAction { get => _horizonAction; private set => Change(ref _horizonAction, value, nameof(HorizonAction)); }
        public bool HorizonNothing { get => HorizonAction == LimitAction.Nothing; set { if (value) { HorizonAction = LimitAction.Nothing; } } }
        public bool HorizonStop { get => HorizonAction == LimitAction.Stop; set { if (value) { HorizonAction = LimitAction.Stop; } } }
        public bool HorizonParks { get => HorizonAction == LimitAction.Park; set { if (value) { HorizonAction = LimitAction.Park; } } }

        private string _horizonPark;
        public string HorizonPark { get => _horizonPark; set => Change(ref _horizonPark, value, nameof(HorizonPark)); }

        private bool _refuseLowSlews;
        public bool RefuseLowSlews { get => _refuseLowSlews; set => Change(ref _refuseLowSlews, value, nameof(RefuseLowSlews)); }

        private string _meridianSummary;
        public string MeridianSummary { get => _meridianSummary; private set => Set(ref _meridianSummary, value, nameof(MeridianSummary)); }

        private string _flipNote;
        public string FlipNote { get => _flipNote; private set => Set(ref _flipNote, value, nameof(FlipNote)); }

        private string _preview;
        /// <summary>What the values on the page would do to the current target</summary>
        public string Preview { get => _preview; private set => Set(ref _preview, value, nameof(Preview)); }

        private string _testText;
        public string TestText { get => _testText; private set => Set(ref _testText, value, nameof(TestText)); }

        private string _testButton;
        public string TestButton { get => _testButton; private set => Set(ref _testButton, value, nameof(TestButton)); }

        private bool _canTest;
        public bool CanTest { get => _canTest; private set => Set(ref _canTest, value, nameof(CanTest)); }

        private bool _isTesting;
        public bool IsTesting
        {
            get => _isTesting;
            private set
            {
                Set(ref _isTesting, value, nameof(IsTesting));
                OnPropertyChanged(nameof(CanEdit));
            }
        }
        public bool CanEdit => !IsTesting;

        /// <summary>Brings the texts in line with the page and the mount, call on the UI thread</summary>
        public void Refresh()
        {
            var acts = MeridianActs;
            var past = FlipAngle + (acts ? TrackingLimit : 0);
            var summary = !LimitsOn ? "limpOffSummary" : MeridianAction == LimitAction.Stop ? "limpStopsAt"
                : acts ? "limpParksAt" : "limpWarnsAt";
            MeridianSummary = string.Format(Text(summary), past, LimitStatusVm.Duration(TimeSpan.FromMinutes(past / DegreesPerMinute)), MeridianPark);
            FlipNote = FlipAngle > 0 ? string.Format(Text("limpFlipNote"), FlipAngle / DegreesPerMinute) : Text("limpNoFlip");
            Preview = GetPreview();

            if (IsTesting) { return; }
            var simulator = SkySettings.Mount == MountType.Simulator;
            var north = SkySettings.Latitude >= 0;
            CanTest = simulator && north && LimitsOn && SkyServer.IsMountRunning && (!SkyServer.IsSlewing || SkyServer.AtPark);
            TestButton = Text("limpTest");
            if (TestText != null && _tested) { return; }
            TestText = !simulator ? Text("limpTestReal") : !north ? Text("limpTestSouth")
                : !SkyServer.IsMountRunning ? Text("limpTestConnect") : !LimitsOn ? Text("limOffDetail") : Text("limpTestAbout");
        }

        private string GetPreview()
        {
            if (!LimitsOn) { return Text("limOffDetail"); }
            if (!SkyServer.IsMountRunning || !SkyServer.Tracking || SkyServer.IsSlewing) { return Text("limpNoTarget"); }

            var input = LimitStatusVm.CurrentInput();
            input.HourAngleLimit = FlipAngle;
            input.AxisTrackingLimit = TrackingLimit;
            input.MeridianStop = MeridianAction == LimitAction.Stop;
            input.MeridianPark = MeridianAction == LimitAction.Park;
            input.HorizonLimit = HorizonLimit;
            input.HorizonStop = HorizonAction == LimitAction.Stop;
            input.HorizonPark = HorizonAction == LimitAction.Park;
            LimitStatusVm.Describe(LimitForecast.Create(input), MeridianPark, HorizonPark, out var headline, out var detail);
            return $"{headline}. {detail}".Trim();
        }

        #region Test on the simulator

        private bool _tested;

        private async void StartOrStopTest()
        {
            if (IsTesting)
            {
                StopTest();
                return;
            }

            try
            {
                _save(this);
                _tested = true;
                TestText = string.Empty;
                TestButton = Text("limpTestStop");
                IsTesting = true;
                _test = new CancellationTokenSource();
                var token = _test.Token;
                await Task.Run(() => TestLimits(token));
            }
            catch (Exception ex)
            {
                MonitorLog.LogToMonitor(new MonitorEntry
                {
                    Datetime = HiResDateTime.UtcNow, Device = MonitorDevice.Ui, Category = MonitorCategory.Interface,
                    Type = MonitorType.Error, Method = MethodBase.GetCurrentMethod()?.Name,
                    Thread = Thread.CurrentThread.ManagedThreadId, Message = $"{ex.Message}|{ex.StackTrace}"
                });
                AddLine(string.Format(Text("limpTestError"), ex.Message));
            }
            finally
            {
                IsTesting = false;
                _test?.Dispose();
                _test = null;
                Refresh();
            }
        }

        private void StopTest()
        {
            if (_test == null) { return; }
            _test.Cancel();
            SkyServer.AbortSlewAsync(false);
        }

        private void TestLimits(CancellationToken token)
        {
            var mount = new SimulatedMount();
            var warnOnly = MeridianAction == LimitAction.Nothing;
            AddLine(Text("limpTestMeridian"));
            var plan = LimitTestPlan.Meridian(FlipAngle + (warnOnly ? 0 : TrackingLimit));
            var outcome = LimitTest.Run(mount, plan, warnOnly, token, out var position);
            Report("limpMeridianIs", outcome, position, MeridianPark);
            if (outcome == LimitTestOutcome.Interrupted) { return; }

            if (HorizonAction == LimitAction.Nothing)
            {
                AddLine(Text("limpHorizonNotSet"));
            }
            else
            {
                var horizon = LimitTestPlan.Horizon(HorizonLimit, SkySettings.Latitude);
                if (horizon == null) { AddLine(Text("limpHorizonNever")); }
                else
                {
                    AddLine(Text("limpTestHorizon"));
                    outcome = LimitTest.Run(mount, horizon.Value, false, token, out position);
                    Report("limpHorizonIs", outcome, position, HorizonPark);
                    if (outcome == LimitTestOutcome.Interrupted) { return; }
                }
            }
            // A parked simulator would be taken for a parked mount when a real one is connected next
            mount.GoHome(token);
            if (token.IsCancellationRequested) { AddLine(Text("limpTestInterrupted")); return; }
            AddLine(Text("limpTestDone"));
        }

        private void Report(string limitKey, LimitTestOutcome outcome, double position, string park)
        {
            var where = string.Format(Text(limitKey), position.ToString("0.0"));
            AddLine(outcome == LimitTestOutcome.Interrupted ? Text("limpTestInterrupted")
                : string.Format(Text("limp" + outcome), where, park), true);
        }

        /// <param name="replace">Take the place of the last line, which said what was going on</param>
        private void AddLine(string line, bool replace = false)
        {
            var lines = (TestText ?? string.Empty).Split(new[] { Environment.NewLine }, StringSplitOptions.RemoveEmptyEntries).ToList();
            if (replace && lines.Count > 0) { lines.RemoveAt(lines.Count - 1); }
            lines.Add(line);
            TestText = string.Join(Environment.NewLine, lines);
        }

        /// <summary>The running mount, but only while it is the simulator</summary>
        private sealed class SimulatedMount : ILimitTestMount
        {
            public double AxisX => SkyServer.AppAxisX;
            public double Altitude => SkyServer.Altitude;
            public bool Tracking
            {
                get => SkyServer.Tracking;
                set { if (value) { Check(); } SkyServer.Tracking = value; }
            }
            public bool LimitAlarm => SkyServer.LimitAlarm;
            public bool Parking => SkyServer.AtPark || SkyServer.SlewState == SlewType.SlewPark;
            public bool Parked => SkyServer.AtPark;

            public void Slew(double axisX, double axisY)
            {
                Check();
                SkyServer.SlewAxes(axisX, axisY, SlewType.SlewMoveAxis, false);
                Thread.Sleep(1000); // the position and the limits are read a few times a second
            }

            /// <summary>Returns when it is there, so that the next test can start at once</summary>
            public void GoHome(CancellationToken token)
            {
                Check();
                SkyServer.AtPark = false;
                SkyServer.GoToHome();
                for (var i = 0; i < 600 && (i < 5 || SkyServer.IsSlewing); i++)
                {
                    if (token.WaitHandle.WaitOne(200)) { return; }
                }
            }

            private static void Check()
            {
                if (SkySettings.Mount != MountType.Simulator || !SkyServer.IsMountRunning)
                {
                    throw new InvalidOperationException("The limit test only runs on the simulator");
                }
            }
        }

        #endregion

        private static LimitAction ActionOf(bool stop, bool park) => park ? LimitAction.Park : stop ? LimitAction.Stop : LimitAction.Nothing;

        private string KnownPark(string name) => ParkNames.Contains(name) ? name : ParkNames.FirstOrDefault();

        private static string Text(string key) => Application.Current.Resources[key]?.ToString() ?? key;

        private void Change<T>(ref T field, T value, string name)
        {
            if (Equals(field, value)) { return; }
            field = value;
            _tested = false;
            OnPropertyChanged(name);
            Refresh();
        }

        private void Set<T>(ref T field, T value, string name)
        {
            if (Equals(field, value)) { return; }
            field = value;
            OnPropertyChanged(name);
        }
    }
}
