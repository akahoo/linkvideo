package cn.lokmir.doucun;

import java.io.*;
import java.util.concurrent.*;

// One batch, one speculative file. Only the ordered consumer validates and commits it.
final class ImageAhead implements AutoCloseable {
    interface Fetch { void run(File file) throws IOException; }
    private final ExecutorService worker=Executors.newSingleThreadExecutor();
    private Future<File> next;
    private int index;
    private volatile boolean disabled;
    void slowDown(){disabled=true;}
    void start(int position,File directory,Fetch fetch){
        if(disabled||next!=null)return;
        index=position;
        next=worker.submit(()->{
            File file=null;
            try{
                file=File.createTempFile("ahead",".part",directory);
                fetch.run(file);
                return file;
            }catch(IOException|RuntimeException failure){
                disabled=true;
                if(file!=null)file.delete();
                return null;
            }
        });
    }
    boolean attempted(int position){return next!=null&&index==position;}
    File take(int position){
        if(next==null)return null;
        boolean interrupted=false;
        try{
            // The owner disconnects both requests on pause. Join before allowing a new batch.
            for(;;)try{
                File file=next.get();
                if(position==index)return file;
                if(file!=null)file.delete();
                return null;
            }catch(InterruptedException e){interrupted=true;}
        }catch(ExecutionException e){disabled=true;return null;}
        finally{next=null;if(interrupted)Thread.currentThread().interrupt();}
    }
    public void close(){
        worker.shutdown();
        File unused=take(index);
        if(unused!=null)unused.delete();
    }
}
