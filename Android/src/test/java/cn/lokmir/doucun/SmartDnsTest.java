package cn.lokmir.doucun;

import java.net.*;
import java.util.*;
import okhttp3.Dns;
import org.junit.Test;
import static org.junit.Assert.*;

public class SmartDnsTest {
    @Test public void switchesOnlyOnLookupFailure()throws Exception{
        List<String> calls=new ArrayList<>();
        Dns fail=host->{calls.add("fail");throw new UnknownHostException();};
        Dns good=host->{calls.add("good");return List.of(InetAddress.getByName("203.0.113.2"));};
        assertEquals(1,SmartDns.lookup("m.douyin.com",good,fail).size());
        assertEquals(List.of("good"),calls);
        calls.clear();
        assertEquals(1,SmartDns.lookup("m.douyin.com",fail,good).size());
        assertEquals(List.of("fail","good"),calls);
        assertThrows(UnknownHostException.class,()->SmartDns.lookup("m.douyin.com",fail,fail));
        assertThrows(UnknownHostException.class,()->SmartDns.lookup("m.douyin.com",h->List.of(InetAddress.getLoopbackAddress())));
    }
}
