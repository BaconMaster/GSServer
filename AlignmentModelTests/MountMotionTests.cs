using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.Linq;
using System.Text;
using System.Threading;
using GS.Shared.Transport;
using GS.SkyWatcher;
using Microsoft.VisualStudio.TestTools.UnitTesting;

namespace AlignmentModelTests
{
    /// <summary>
    /// A Sky-Watcher mount on the other end of the serial port. It follows the motor controller protocol, keeps
    /// moving until told otherwise, needs time to stop and refuses a new motion mode while it is moving
    /// </summary>
    internal sealed class SimulatedMount : ISerialPort
    {
        public const long StepsPerRev = 9024000;
        private const long TimerFreq = 64935;
        private const int HighSpeedRatio = 16;
        private const double GotoStepsPerSecond = 90 * StepsPerRev / 360.0;

        private sealed class Axis
        {
            public double Steps;      // position
            public double Speed;      // steps per second, signed
            public double? Target;    // where a goto ends
            public double StopAt = double.PositiveInfinity;
            public bool Goto, Fast, Backward;
            public long Period = 1000, Increment;

            public bool Running => Speed != 0;
        }

        private readonly object _lock = new object();
        private readonly Stopwatch _clock = Stopwatch.StartNew();
        private readonly Axis[] _axes = { new Axis(), new Axis() };
        private readonly StringBuilder _replies = new StringBuilder();
        private readonly List<string> _received = new List<string>();
        private double _now;

        /// <summary>How long an axis takes to stop after a normal stop command</summary>
        public double StopSeconds = 0.2;
        /// <summary>Command in, true if its reply gets lost although the mount acts on it</summary>
        public Func<string, bool> LoseReply = _ => false;
        /// <summary>Command in, true if it never reaches the mount</summary>
        public Func<string, bool> LoseCommand = _ => false;

        public int ReadTimeout => 50;
        public bool IsOpen => true;
        public void Open() { }
        public void Dispose() { }
        public void DiscardOutBuffer() { }

        public string[] Received
        {
            get { lock (_lock) { return _received.ToArray(); } }
        }

        public void ClearReceived()
        {
            lock (_lock) { _received.Clear(); }
        }

        /// <summary>Degrees</summary>
        public double Position(AxisId axis)
        {
            lock (_lock) { Advance(); return _axes[(int)axis].Steps * 360 / StepsPerRev; }
        }

        /// <summary>Degrees per second</summary>
        public double Rate(AxisId axis)
        {
            lock (_lock) { Advance(); return _axes[(int)axis].Speed * 360 / StepsPerRev; }
        }

        public void DiscardInBuffer() => ReadExisting();

        public string ReadExisting()
        {
            lock (_lock)
            {
                var text = _replies.ToString();
                _replies.Clear();
                return text;
            }
        }

        public void Write(string data)
        {
            lock (_lock)
            {
                var command = data.Trim();
                if (LoseCommand(command)) { return; }
                Advance();
                _received.Add(command);
                var reply = Handle(command[1], _axes[command[2] - '1'], command.Substring(3));
                if (!LoseReply(command)) { _replies.Append(reply + "\r"); }
            }
        }

        private void Advance()
        {
            var now = _clock.Elapsed.TotalSeconds;
            foreach (var axis in _axes)
            {
                var from = _now;
                var until = Math.Min(now, axis.StopAt);
                axis.Steps += axis.Speed * Math.Max(0, until - from);
                var arrived = axis.Target.HasValue && (axis.Target.Value - axis.Steps) * axis.Speed <= 0;
                if (arrived) { axis.Steps = axis.Target.Value; }
                if (arrived || now >= axis.StopAt) { Halt(axis); }
            }
            _now = now;
        }

        private static void Halt(Axis axis)
        {
            axis.Speed = 0;
            axis.Target = null;
            axis.StopAt = double.PositiveInfinity;
        }

        private string Handle(char command, Axis axis, string data)
        {
            switch (command)
            {
                case 'e': return "=021105";
                case 'a': return "=" + Hex(StepsPerRev);
                case 'b': return "=" + Hex(TimerFreq);
                case 'g': return "=" + HighSpeedRatio.ToString("X2");
                case 'j':
                case 'd': return "=" + Hex((long)Math.Round(axis.Steps) + 0x800000);
                case 'q': return "=000000";
                case 'f':
                    var mode = (axis.Goto ? 0 : 1) | (axis.Backward ? 2 : 0) | (axis.Fast ? 4 : 0);
                    return $"={mode:X}{(axis.Running ? 1 : 0)}1";
                case 'G':
                    if (axis.Running) { return "!2"; }
                    axis.Goto = data[0] == '0' || data[0] == '2';
                    axis.Fast = data[0] == '0' || data[0] == '3';
                    axis.Backward = (data[1] - '0') % 2 == 1;
                    return "=";
                case 'H':
                    axis.Increment = Number(data);
                    return "=";
                case 'I':
                    axis.Period = Number(data);
                    if (axis.Running && !axis.Goto) { axis.Speed = SlewSpeed(axis); }
                    return "=";
                case 'J':
                    if (axis.Running) { return "!2"; }
                    var sign = axis.Backward ? -1 : 1;
                    axis.Speed = axis.Goto ? sign * GotoStepsPerSecond : SlewSpeed(axis);
                    if (axis.Goto) { axis.Target = axis.Steps + sign * axis.Increment; }
                    return "=";
                case 'K':
                    if (axis.Running) { axis.StopAt = Math.Min(axis.StopAt, _now + StopSeconds); }
                    return "=";
                case 'L':
                    Halt(axis);
                    return "=";
                default: return "=";
            }
        }

        private static double SlewSpeed(Axis axis)
        {
            return (axis.Backward ? -1.0 : 1.0) * TimerFreq / axis.Period * (axis.Fast ? HighSpeedRatio : 1);
        }

        // least significant byte first
        private static string Hex(long value) => $"{value & 0xFF:X2}{value >> 8 & 0xFF:X2}{value >> 16 & 0xFF:X2}";

        private static long Number(string hex)
        {
            return Enumerable.Range(0, 3).Sum(i => long.Parse(hex.Substring(i * 2, 2), NumberStyles.HexNumber) << (8 * i));
        }
    }

    /// <summary>
    /// What the mount ends up doing when it is told to slew, go to a position or stop, also over a bad connection
    /// </summary>
    [TestClass]
    [DoNotParallelize]
    public class MountMotionTests
    {
        private const double Sidereal = 360 / 86164.09065;
        private const double Step = 360.0 / SimulatedMount.StepsPerRev;

        private SimulatedMount _mount;

        [TestInitialize]
        public void Connect()
        {
            _mount = new SimulatedMount();
            SkyQueue.Start(_mount, new[] { 0, 0 }, new[] { 0.0, 0.0 });
            Run(new SkyLoadDefaultMountSettings(SkyQueue.NewId));
            _mount.ClearReceived();
        }

        [TestCleanup]
        public void Disconnect()
        {
            SkyQueue.PowerSuspended = false;
            SkyQueue.Stop();
        }

        private static void Run(ISkyCommand command)
        {
            var result = SkyQueue.GetCommandResult(command);
            Assert.IsTrue(result.Successful, $"{command.GetType().Name}: {result.Exception}");
        }

        private static ISkyCommand Slew(AxisId axis, double rate) => new SkyAxisSlew(SkyQueue.NewId, axis, rate);
        private static ISkyCommand GoTo(AxisId axis, double degrees) => new SkyAxisGoToTarget(SkyQueue.NewId, axis, degrees);
        private static ISkyCommand Stop(AxisId axis) => new SkyAxisStop(SkyQueue.NewId, axis);

        private static AxisId Other(AxisId axis) => axis == AxisId.Axis1 ? AxisId.Axis2 : AxisId.Axis1;

        private void WaitUntilStopped(AxisId axis)
        {
            Assert.IsTrue(SpinWait.SpinUntil(() => _mount.Rate(axis) == 0, 10000), $"{axis} is still moving");
        }

        [TestMethod]
        [DataRow(Sidereal)]
        [DataRow(Sidereal / 2)]
        [DataRow(0.1)]
        [DataRow(0.53)] // just below and above where the high speed mode starts
        [DataRow(0.54)]
        [DataRow(3.4)]
        public void SlewGoesTheRightWayAtTheRightRate(double rate)
        {
            foreach (var axis in new[] { AxisId.Axis1, AxisId.Axis2 })
            foreach (var asked in new[] { rate, -rate })
            {
                Run(Slew(axis, asked));
                // the mount takes the rate as a whole number of timer ticks, which is coarse near the top of each mode
                Assert.AreEqual(asked, _mount.Rate(axis), rate * (rate < 0.01 ? 0.002 : 0.06));
                Assert.AreEqual(0, _mount.Rate(Other(axis)));
                Run(Slew(axis, 0));
                Assert.AreEqual(0, _mount.Rate(axis), "a rate of zero has to stop the axis");
            }
        }

        [TestMethod]
        [DataRow(false)]
        [DataRow(true)]
        public void GoToEndsOnTheTarget(bool southern)
        {
            Run(new SkySetSouthernHemisphere(SkyQueue.NewId, southern));
            var random = new Random(1);
            for (var i = 0; i < 20; i++)
            {
                var axis = i % 2 == 0 ? AxisId.Axis1 : AxisId.Axis2;
                var target = i % 5 == 0
                    ? _mount.Position(axis) + random.NextDouble() - 0.5 // short enough for the low speed mode
                    : random.NextDouble() * 200 - 100;
                var other = _mount.Position(Other(axis));

                Run(GoTo(axis, target));
                WaitUntilStopped(axis);

                Assert.AreEqual(target, _mount.Position(axis), 2 * Step);
                Assert.AreEqual(other, _mount.Position(Other(axis)), "the other axis moved");
            }
        }

        [TestMethod]
        public void StopEndsAGoToShortOfTheTarget()
        {
            Run(GoTo(AxisId.Axis1, 170));
            Run(Stop(AxisId.Axis1));
            WaitUntilStopped(AxisId.Axis1);
            Assert.IsLessThan(160, _mount.Position(AxisId.Axis1));
        }

        [TestMethod]
        [DataRow(3.0)]
        [DataRow(Sidereal)]
        public void ChangingDirectionStopsTheAxisFirst(double rate)
        {
            Run(Slew(AxisId.Axis1, rate));
            _mount.ClearReceived();

            Run(Slew(AxisId.Axis1, -rate));

            Assert.IsLessThan(0, _mount.Rate(AxisId.Axis1));
            var received = _mount.Received.ToList();
            var stop = received.IndexOf(":K1");
            Assert.IsGreaterThanOrEqualTo(0, stop, "no stop was sent");
            Assert.IsGreaterThan(stop, received.FindIndex(c => c.StartsWith(":G1", StringComparison.Ordinal)));
            Assert.AreEqual(1, received.Count(c => c.StartsWith(":G1", StringComparison.Ordinal)), "the mode was changed before the axis had stopped");
        }

        [TestMethod]
        public void AStopThatGetsLostIsSentAgain()
        {
            Run(Slew(AxisId.Axis2, 3));
            var lost = 0;
            _mount.LoseCommand = c => c == ":K2" && lost++ < 3;

            Run(Stop(AxisId.Axis2));

            WaitUntilStopped(AxisId.Axis2);
            Assert.AreEqual(4, lost);
        }

        [TestMethod]
        public void LosingAllRepliesStopsBothAxes()
        {
            Run(Slew(AxisId.Axis1, 3));
            Run(Slew(AxisId.Axis2, -3));
            _mount.LoseReply = c => true;

            var command = SkyQueue.GetCommandResult(Slew(AxisId.Axis1, 2));

            Assert.IsFalse(command.Successful, "the command can't have worked");
            WaitUntilStopped(AxisId.Axis1);
            WaitUntilStopped(AxisId.Axis2);
        }

        [TestMethod]
        [Timeout(60000)]
        public void AnAxisThatWillNotStopIsNotSentTheOtherWay()
        {
            Run(Slew(AxisId.Axis1, 1));
            _mount.StopSeconds = 1000;

            var command = SkyQueue.GetCommandResult(Slew(AxisId.Axis1, -1));

            Assert.IsFalse(command.Successful, "the axis never stopped, so the slew can't have started");
            Assert.IsGreaterThan(0, _mount.Rate(AxisId.Axis1));
            Assert.IsFalse(_mount.Received.Skip(1).SkipWhile(c => c != ":K1").Contains(":J1"), "motion was started on a moving axis");
        }

        [TestMethod]
        public void NothingMovesWhileThePcIsGoingToSleep()
        {
            SkyQueue.PowerSuspended = true;

            Assert.IsFalse(SkyQueue.GetCommandResult(Slew(AxisId.Axis1, 3)).Successful);
            Assert.IsFalse(SkyQueue.GetCommandResult(GoTo(AxisId.Axis2, 30)).Successful);

            Assert.AreEqual(0, _mount.Received.Length);
        }

        [TestMethod]
        public void GoingToSleepStopsBothAxes()
        {
            Run(Slew(AxisId.Axis1, 3));
            Run(Slew(AxisId.Axis2, Sidereal));
            SkyQueue.PowerSuspended = true;

            Assert.IsTrue(SkyQueue.TrySendSuspendStop(TimeSpan.FromSeconds(1), out var detail), detail);

            WaitUntilStopped(AxisId.Axis1);
            WaitUntilStopped(AxisId.Axis2);
        }
    }
}
